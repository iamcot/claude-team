import AppKit
import Foundation
import ClaudeTeamCore

/// State of the Jira page: sign-in, the user's issues, the team's active sprint board and the issue detail.
/// Talks to `JiraClient`, read-only.
@MainActor
final class JiraStore: ObservableObject {
    enum Phase: Equatable {
        case idle
        case signingIn
        case loading
        case failed(String)
    }

    enum Mode: String {
        case mine, board
    }

    nonisolated static let filtersKey = "claudeteam.jira.filters"
    static let filterKey = "claudeteam.jira.filter"
    static let sortKey = "claudeteam.jira.sort"
    static let groupKey = "claudeteam.jira.group"
    static let modeKey = "claudeteam.jira.mode"
    static let boardKey = "claudeteam.jira.board"

    @Published private(set) var phase: Phase = .idle
    /// A token is stored (it may still turn out expired on the next call).
    @Published private(set) var signedIn = false
    @Published var mode: Mode = Mode(rawValue: UserDefaults.standard.string(forKey: JiraStore.modeKey) ?? "") ?? .mine {
        didSet {
            UserDefaults.standard.set(mode.rawValue, forKey: Self.modeKey)
            loadIfNeeded()
        }
    }

    // My issues
    @Published private(set) var issues: [JiraIssue] = []
    @Published private(set) var total: Int?
    /// Tool output that could not be read as issues (shown as text).
    @Published private(set) var rawText: String?
    @Published private(set) var loadedAt: Date?
    /// Saved JQL filters (Manage Filters…); the chosen one feeds My Issues.
    @Published var filters: [JiraFilter] = JiraFilter.load() {
        didSet { JiraFilter.save(filters) }
    }
    @Published var filterId: String = UserDefaults.standard.string(forKey: JiraStore.filterKey) ?? JiraFilter.defaults[0].id {
        didSet {
            UserDefaults.standard.set(filterId, forKey: Self.filterKey)
            if oldValue != filterId, signedIn { refresh() }
        }
    }
    var currentFilter: JiraFilter { filters.first { $0.id == filterId } ?? filters.first ?? JiraFilter.defaults[0] }

    /// Narrowing inside the loaded list (no new request): picked values per field, empty = all.
    /// Kept between launches (`claudeteam.jira.picked.<field>`).
    @Published var pickedStatus: Set<String> = JiraStore.loadPicked("status") { didSet { Self.savePicked("status", pickedStatus) } }
    @Published var pickedType: Set<String> = JiraStore.loadPicked("type") { didSet { Self.savePicked("type", pickedType) } }
    @Published var pickedPriority: Set<String> = JiraStore.loadPicked("priority") { didSet { Self.savePicked("priority", pickedPriority) } }
    @Published var pickedProject: Set<String> = JiraStore.loadPicked("project") { didSet { Self.savePicked("project", pickedProject) } }

    static func loadPicked(_ field: String) -> Set<String> {
        Set(UserDefaults.standard.stringArray(forKey: "claudeteam.jira.picked.\(field)") ?? [])
    }

    static func savePicked(_ field: String, _ v: Set<String>) {
        UserDefaults.standard.set(Array(v).sorted(), forKey: "claudeteam.jira.picked.\(field)")
    }
    @Published var sort: JiraSort = JiraSort(rawValue: UserDefaults.standard.string(forKey: JiraStore.sortKey) ?? "") ?? .server {
        didSet { UserDefaults.standard.set(sort.rawValue, forKey: Self.sortKey) }
    }
    @Published var grouping: JiraGrouping = JiraGrouping(rawValue: UserDefaults.standard.string(forKey: JiraStore.groupKey) ?? "") ?? .project {
        didSet { UserDefaults.standard.set(grouping.rawValue, forKey: Self.groupKey) }
    }

    // Sprint board
    @Published private(set) var board: JiraBoard? = JiraStore.savedBoard()
    /// Team filter: JQL added to the sprint's issues (e.g. `component in (Team_A)`). Set in Settings ▸ Jira
    /// or from the board, one value for the whole app, so each team sets its own.
    static let teamFilterKey = "claudeteam.jira.teamFilter"
    /// Custom field holding story points (`customfield_…`); empty = find it by name once.
    static let pointsFieldKey = "claudeteam.jira.storyPointsField"
    /// Burndown and progress by story points (when issues have them) or by issue count.
    static let byPointsKey = "claudeteam.jira.burndownByPoints"
    private var pointsLookupDone = false

    var byPoints: Bool {
        (UserDefaults.standard.object(forKey: Self.byPointsKey) as? Bool ?? true) && JiraBurndown.usesPoints(sprintIssues)
    }

    /// Looks up the story points field again (Settings ▸ Jira ▸ Detect) and reloads the board.
    func detectPointsField() async -> String? {
        let f = try? await client.findStoryPointsField()
        UserDefaults.standard.set(f ?? "", forKey: Self.pointsFieldKey)
        pointsLookupDone = true
        if board != nil, signedIn { refreshBoard(keepSprint: true) }
        return f ?? nil
    }

    func setPointsField(_ id: String) {
        UserDefaults.standard.set(id.trimmingCharacters(in: .whitespaces), forKey: Self.pointsFieldKey)
        pointsLookupDone = true
        if board != nil, signedIn { refreshBoard(keepSprint: true) }
    }
    @Published private(set) var boardJQL: String = UserDefaults.standard.string(forKey: JiraStore.teamFilterKey) ?? ""

    func setBoardJQL(_ jql: String) {
        let j = jql.trimmingCharacters(in: .whitespacesAndNewlines)
        UserDefaults.standard.set(j, forKey: Self.teamFilterKey)
        guard j != boardJQL else { return }
        boardJQL = j
        if board != nil, signedIn { refreshBoard(keepSprint: true) }
    }
    @Published private(set) var boardPhase: Phase = .idle
    @Published private(set) var boardResults: [JiraBoard]?
    @Published private(set) var searchingBoards = false
    @Published private(set) var sprints: [JiraSprint] = []
    @Published private(set) var sprint: JiraSprint?
    @Published private(set) var sprintIssues: [JiraIssue] = []
    @Published private(set) var sprintRaw: String?
    @Published private(set) var boardLoadedAt: Date?
    @Published private(set) var changes: JiraSprintChanges?
    @Published private(set) var health: JiraSprintHealth?
    @Published private(set) var healthLoading = false
    @Published private(set) var healthNote: String?
    private var snapshots: [String: JiraSnapshotStore.Day] = [:]
    private var entered: [String: Date] = [:]
    /// Status each `entered` date belongs to (refetched when the status changes).
    private var enteredStatus: [String: String] = [:]
    private var dev: [String: JiraDevInfo] = [:]
    private let snapshotStore = JiraSnapshotStore()
    private var healthTask: Task<Void, Never>?

    // Issue detail (sheet)
    @Published var detailKey: String?
    @Published private(set) var detail: JiraIssueDetail?
    @Published private(set) var detailError: String?

    private(set) var client = JiraClient()
    private var task: Task<Void, Never>?
    private var boardTask: Task<Void, Never>?
    private var detailTask: Task<Void, Never>?

    var hasServer: Bool { client.isConfigured }
    var serverHost: String { hasServer ? client.server.host ?? client.server.absoluteString : "" }
    /// For the field in Settings; empty = none yet.
    var serverAddress: String { hasServer ? client.server.absoluteString : "" }

    /// Settings ▸ Jira ▸ Save. False when `text` is not a web address; empty text removes the server.
    func setServer(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.isEmpty || JiraClient.parseServer(t) != nil else { return false }
        guard t != serverAddress else { return true }
        UserDefaults.standard.set(t, forKey: JiraClient.serverKey)
        task?.cancel()
        boardTask?.cancel()
        healthTask?.cancel()
        detailTask?.cancel()
        client = JiraClient()
        webSignedIn = client.webBase.map { JiraWebSession.hasSession(for: $0) } ?? false
        clear()
        loadIfNeeded()
        return true
    }

    /// The user's name as Jira shows it, learned from the assignee of their own issues ("Only mine" on the board).
    var myName: String? { issues.lazy.compactMap(\.assignee).first }

    /// Project keys of the user's issues, offered as board searches.
    var myProjects: [String] {
        var seen: [String] = []
        for i in issues where !seen.contains(i.project) { seen.append(i.project) }
        return seen
    }

    /// Signed in to Jira's web site in the app (only for avatars).
    @Published private(set) var webSignedIn = false

    func signInWeb() {
        guard let base = client.webBase else { return }
        JiraWebLogin.open(base: base) { [weak self] ok in
            self?.webSignedIn = ok || (self?.webSignedIn ?? false)
        }
    }

    func signOutWeb() {
        JiraWebSession.clear(host: client.webBase?.host ?? "")
        webSignedIn = false
        Task { await client.clearAvatarCache() }
        NotificationCenter.default.post(name: .jiraWebSession, object: nil)
    }

    /// The app's one store (context menus of rows and cards reach "Work on this" through it).
    static weak var current: JiraStore?

    init() {
        JiraWebSession.restore()
        webSignedIn = client.webBase.map { JiraWebSession.hasSession(for: $0) } ?? false
        Self.current = self
        Task { [weak self] in
            guard let self else { return }
            let has = await self.client.hasToken
            self.signedIn = has
        }
    }

    func loadIfNeeded() {
        Task {
            let has = await client.hasToken
            signedIn = has
            guard has else { return }
            // The board's "Only mine" needs the user's name, which comes from their own issues.
            if loadedAt == nil, phase == .idle { refresh() }
            if mode == .board, boardLoadedAt == nil, boardPhase == .idle, board != nil { refreshBoard() }
        }
    }

    // MARK: Sign-in

    func signIn() {
        task?.cancel()
        phase = .signingIn
        task = Task { [client] in
            do {
                try await client.signIn { url in
                    DispatchQueue.main.async { NSWorkspace.shared.open(url) }
                }
                signedIn = true
                NSApp.activate(ignoringOtherApps: true)
                phase = .idle
                refresh()
                if mode == .board, board != nil { refreshBoard() }
            } catch OAuthError.cancelled {
                phase = .idle
            } catch is CancellationError {
                phase = .idle
            } catch {
                DiagLog.shared.log("jira: sign-in failed: \(error)")
                phase = .failed(error.localizedDescription)
            }
        }
    }

    func cancel() {
        task?.cancel()
        task = nil
        phase = .idle
    }

    func signOut() {
        task?.cancel()
        boardTask?.cancel()
        Task {
            await client.signOut()
            clear()
        }
    }

    private func clear() {
        signedIn = false
        issues = []
        total = nil
        rawText = nil
        loadedAt = nil
        sprintIssues = []
        sprints = []
        sprint = nil
        boardLoadedAt = nil
        phase = .idle
        boardPhase = .idle
    }

    /// Shared handling of "not signed in" and other errors.
    private func failure(_ error: Error, set: (Phase) -> Void) {
        if (error as? JiraError) == .notSignedIn {
            signedIn = false
            set(.idle)
        } else {
            DiagLog.shared.log("jira: \(error)")
            set(.failed(error.localizedDescription))
        }
    }

    // MARK: My issues

    func refresh() {
        task?.cancel()
        phase = .loading
        let jql = currentFilter.jql
        task = Task { [client] in
            do {
                let r = try await client.search(jql: jql, limit: 100)
                guard !Task.isCancelled else { return }
                issues = r.issues
                total = r.total
                rawText = r.rawText
                loadedAt = Date()
                signedIn = true
                phase = .idle
            } catch is CancellationError {
            } catch {
                guard !Task.isCancelled else { return }
                failure(error) { phase = $0 }
            }
        }
    }

    // MARK: Sprint board

    private static func savedBoard() -> JiraBoard? {
        UserDefaults.standard.data(forKey: boardKey).flatMap { try? JSONDecoder().decode(JiraBoard.self, from: $0) }
    }

    func searchBoards(_ query: String) {
        searchingBoards = true
        boardTask?.cancel()
        boardTask = Task { [client] in
            do {
                let found = try await client.boards(matching: query)
                guard !Task.isCancelled else { return }
                boardResults = found
                searchingBoards = false
                boardPhase = .idle
            } catch is CancellationError {
            } catch {
                searchingBoards = false
                failure(error) { boardPhase = $0 }
            }
        }
    }

    func choose(_ b: JiraBoard) {
        board = b
        boardResults = nil
        if let data = try? JSONEncoder().encode(b) { UserDefaults.standard.set(data, forKey: Self.boardKey) }
        sprint = nil
        refreshBoard()
    }

    /// Back to the board picker.
    func changeBoard() {
        boardTask?.cancel()
        board = nil
        sprints = []
        sprint = nil
        sprintIssues = []
        boardLoadedAt = nil
        boardPhase = .idle
        healthTask?.cancel()
        healthLoading = false
        health = nil
        changes = nil
        UserDefaults.standard.removeObject(forKey: Self.boardKey)
    }

    func chooseSprint(_ s: JiraSprint) {
        sprint = s
        refreshBoard(keepSprint: true)
    }

    /// Active sprints of the board, then the issues of the chosen (or first) one.
    func refreshBoard(keepSprint: Bool = false) {
        guard let board else { return }
        boardTask?.cancel()
        boardPhase = .loading
        let wanted = keepSprint ? sprint?.id : nil
        let jql = boardJQL
        let lookup = !pointsLookupDone && (UserDefaults.standard.string(forKey: Self.pointsFieldKey) ?? "").isEmpty
        boardTask = Task { [client] in
            do {
                let list = try await client.sprints(boardId: board.id, state: "active")
                guard !Task.isCancelled else { return }
                sprints = list
                guard let s = list.first(where: { $0.id == wanted }) ?? list.first else {
                    sprint = nil
                    sprintIssues = []
                    boardLoadedAt = Date()
                    boardPhase = .idle
                    return
                }
                sprint = s
                // With a board filter the sprint is read through JQL (the sprint tool takes no JQL).
                if lookup {
                    pointsLookupDone = true
                    if let f = try? await client.findStoryPointsField() {
                        UserDefaults.standard.set(f, forKey: Self.pointsFieldKey)
                    }
                }
                let pf = UserDefaults.standard.string(forKey: Self.pointsFieldKey) ?? ""
                let extra = pf.isEmpty ? [] : [pf]
                var r = jql.isEmpty
                    ? try await client.sprintIssues(sprintId: s.id, extraFields: extra)
                    : try await client.search(jql: "sprint = \(s.id) AND (\(jql))", limit: 300, extraFields: extra)
                if !pf.isEmpty {
                    for k in r.issues.indices { r.issues[k].points = JiraIssueParser.number(in: r.issues[k].raw, field: pf) }
                }
                guard !Task.isCancelled else { return }
                sprintIssues = r.issues
                sprintRaw = r.rawText
                boardLoadedAt = Date()
                boardPhase = .idle
                afterSprintLoad(board: board, sprint: s)
            } catch is CancellationError {
            } catch {
                guard !Task.isCancelled else { return }
                failure(error) { boardPhase = $0 }
            }
        }
    }

    // MARK: Sprint health and changes

    /// Snapshot today, compare with the last earlier snapshot, then fetch dates and dev info for the health view.
    private func afterSprintLoad(board: JiraBoard, sprint: JiraSprint) {
        // One snapshot file per board filter, so changing the filter does not show as added/removed issues.
        let key = boardJQL.isEmpty ? sprint.id : sprint.id + "f" + String(Self.stableHash(boardJQL), radix: 36)
        snapshots = snapshotStore.save(board: board.id, sprint: key, issues: sprintIssues)
        changes = JiraSprintChanges.compute(issues: sprintIssues, snapshots: snapshots)
        recomputeHealth()
        healthTask?.cancel()
        let issues = sprintIssues
        healthLoading = true
        healthNote = nil
        healthTask = Task { [client] in
            var notes: [String] = []
            // Linked code for everything that has started.
            let started = issues.filter { JiraSprintHealth.category($0) > 0 }.map(\.key)
            do {
                let d = try await client.devInfo(keys: started)
                guard !Task.isCancelled else { return }
                dev.merge(d) { $1 }
                recomputeHealth()
            } catch is CancellationError { return } catch {
                notes.append("Linked code is not available: \(error.localizedDescription)")
            }
            // Days in status for in-progress issues (one call each; kept while the status is unchanged).
            for i in issues where JiraSprintHealth.category(i) == 1 && enteredStatus[i.key] != i.status {
                guard !Task.isCancelled else { return }
                do {
                    if let d = try await client.enteredCurrentStatus(key: i.key, status: i.status) {
                        entered[i.key] = d
                        enteredStatus[i.key] = i.status
                        recomputeHealth()
                    }
                } catch is CancellationError { return } catch {
                    notes.append("Status dates are not available: \(error.localizedDescription)")
                    break
                }
            }
            healthLoading = false
            healthNote = notes.isEmpty ? nil : notes.joined(separator: "\n")
        }
    }

    /// FNV-1a, stable across launches (unlike `hashValue`).
    static func stableHash(_ s: String) -> UInt32 {
        var h: UInt32 = 2166136261
        for b in s.utf8 { h = (h ^ UInt32(b)) &* 16777619 }
        return h
    }

    private func recomputeHealth() {
        health = JiraSprintHealth.compute(issues: sprintIssues, sprint: sprint, entered: entered, dev: dev, snapshots: snapshots)
    }

    // MARK: Claude (orchestrator of the open project)

    /// Sends (prompt, bubble text) to the orchestrator; false when no project is open. Set by `AppModel`.
    var ask: ((String, String) -> Bool)?
    var canAsk: () -> Bool = { false }
    var openThread: ((String) -> Void)?
    /// "Investigate": opens (or reopens) the issue's incident and asks the orchestrator to find the cause. Set by
    /// `AppModel`; false when nothing was sent (no project, or the user cancelled).
    var investigate: ((JiraIssue, JiraIssueDetail?) -> Bool)?
    /// Threads of the open project whose title names an issue key ("Work on this" asks for the key in the title).
    @Published private(set) var linkedThreads: [String: [ChatThread]] = [:]
    @Published var askError: String?
    @Published private(set) var preparing: String?

    func updateLinkedThreads(_ threads: [ChatThread]) {
        var out: [String: [ChatThread]] = [:]
        for t in threads where t.status != .done {
            for k in Set(JiraPrompts.issueKeys(in: t.title)) { out[k, default: []].append(t) }
        }
        if out != linkedThreads { linkedThreads = out }
    }

    private func send(_ prompt: String, display: String) {
        if ask?(prompt, display) == true {
            askError = nil
            closeDetail()
        } else {
            askError = "Open a project first: questions go to its orchestrator."
        }
    }

    /// Uses the open detail when it is this issue, else reads it (description and comments help Claude).
    private func detailFor(_ issue: JiraIssue) async -> JiraIssueDetail? {
        if let d = detail, d.issue.key == issue.key { return d }
        return try? await client.issue(key: issue.key)
    }

    func workOn(_ issue: JiraIssue) {
        guard canAsk() else { askError = "Open a project first: the thread is started by its orchestrator."; return }
        preparing = issue.key
        Task {
            let d = await detailFor(issue)
            preparing = nil
            send(JiraPrompts.workOn(issue, detail: d), display: "Work on \(issue.key): \(issue.summary)")
        }
    }

    func investigateIssue(_ issue: JiraIssue) {
        guard canAsk() else { askError = "Open a project first: the investigation is run by its orchestrator."; return }
        preparing = issue.key
        Task {
            let d = await detailFor(issue)
            preparing = nil
            if investigate?(issue, d) == true {
                askError = nil
                closeDetail()
            }
        }
    }

    func ask(_ question: String, about issue: JiraIssue) {
        let q = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        guard canAsk() else { askError = "Open a project first: questions go to its orchestrator."; return }
        preparing = issue.key
        Task {
            let d = await detailFor(issue)
            preparing = nil
            send(JiraPrompts.ask(q, about: issue, detail: d), display: "\(q)\n(about \(issue.key): \(issue.summary))")
        }
    }

    func askSprint(_ question: String) {
        let q = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        let ctx = JiraPrompts.sprintContext(sprint: sprint, issues: sprintIssues, health: health, changes: changes,
                                            teamFilter: boardJQL, byPoints: byPoints, me: myName)
        send(JiraPrompts.askSprint(q, context: ctx), display: "\(q)\n(about \(sprint?.name ?? "the sprint"), \(sprintIssues.count) issues from Jira)")
    }

    // MARK: Detail

    func showDetail(_ key: String) {
        detailKey = key
        detail = nil
        detailError = nil
        detailTask?.cancel()
        detailTask = Task { [client] in
            do {
                let d = try await client.issue(key: key)
                guard !Task.isCancelled, detailKey == key else { return }
                detail = d
            } catch is CancellationError {
            } catch {
                guard detailKey == key else { return }
                detailError = error.localizedDescription
            }
        }
    }

    func closeDetail() {
        detailTask?.cancel()
        detailKey = nil
        detail = nil
        detailError = nil
    }
}

/// A saved JQL query for My Issues.
struct JiraFilter: Codable, Identifiable, Equatable {
    var id: String
    var name: String
    var jql: String

    static let defaults: [JiraFilter] = [
        JiraFilter(id: "open", name: "Open", jql: JiraClient.assignedJQL),
        JiraFilter(id: "in-progress", name: "In progress",
                   jql: "assignee = currentUser() AND statusCategory = \"In Progress\" ORDER BY updated DESC"),
        JiraFilter(id: "due-soon", name: "Due in 7 days",
                   jql: "assignee = currentUser() AND resolution = Unresolved AND duedate <= 7d ORDER BY duedate ASC"),
        JiraFilter(id: "recent", name: "Updated this week",
                   jql: "assignee = currentUser() AND updated >= -7d ORDER BY updated DESC"),
        JiraFilter(id: "reported", name: "Reported by me",
                   jql: "reporter = currentUser() AND resolution = Unresolved ORDER BY updated DESC"),
        JiraFilter(id: "watching", name: "Watching",
                   jql: "watcher = currentUser() AND resolution = Unresolved ORDER BY updated DESC"),
        JiraFilter(id: "all", name: "All assigned", jql: JiraClient.allAssignedJQL),
    ]

    static func load() -> [JiraFilter] {
        guard let data = UserDefaults.standard.data(forKey: JiraStore.filtersKey),
              let list = try? JSONDecoder().decode([JiraFilter].self, from: data), !list.isEmpty else { return defaults }
        return list
    }

    static func save(_ list: [JiraFilter]) {
        if let data = try? JSONEncoder().encode(list) { UserDefaults.standard.set(data, forKey: JiraStore.filtersKey) }
    }
}

enum JiraSort: String, CaseIterable {
    case server, updated, priority, status, due, created, key

    var title: String {
        switch self {
        case .server: return "Filter's order (JQL)"
        case .updated: return "Recently updated"
        case .priority: return "Priority"
        case .status: return "Status"
        case .due: return "Due date"
        case .created: return "Newest"
        case .key: return "Key"
        }
    }

    /// Highest first; unknown names last.
    static func priorityRank(_ p: String?) -> Int {
        switch (p ?? "").lowercased() {
        case "blocker", "highest", "very high": return 0
        case "critical", "high": return 1
        case "major", "medium": return 2
        case "minor", "low": return 3
        case "trivial", "lowest", "very low": return 4
        default: return 5
        }
    }

    func sorted(_ list: [JiraIssue]) -> [JiraIssue] {
        let indexed = Array(list.enumerated())
        func cmp(_ a: (offset: Int, element: JiraIssue), _ b: (offset: Int, element: JiraIssue)) -> Bool {
            let x = a.element, y = b.element
            switch self {
            case .server: break
            case .updated:
                if x.updated != y.updated { return (x.updated ?? .distantPast) > (y.updated ?? .distantPast) }
            case .priority:
                let rx = Self.priorityRank(x.priority), ry = Self.priorityRank(y.priority)
                if rx != ry { return rx < ry }
            case .status:
                let cx = JiraSprintHealth.category(x), cy = JiraSprintHealth.category(y)
                if cx != cy { return cx > cy }
                if x.status != y.status { return (x.status ?? "") < (y.status ?? "") }
            case .due:
                if x.due != y.due { return (x.due ?? "9999") < (y.due ?? "9999") }
            case .created:
                if x.created != y.created { return (x.created ?? .distantPast) > (y.created ?? .distantPast) }
            case .key:
                if x.project != y.project { return x.project < y.project }
                let nx = Int(x.key.split(separator: "-").last ?? "") ?? 0
                let ny = Int(y.key.split(separator: "-").last ?? "") ?? 0
                if nx != ny { return nx > ny }
            }
            return a.offset < b.offset
        }
        return indexed.sorted(by: cmp).map(\.element)
    }
}

enum JiraGrouping: String, CaseIterable {
    case project, status, type, priority, none

    var title: String {
        switch self {
        case .project: return "Project"
        case .status: return "Status"
        case .type: return "Type"
        case .priority: return "Priority"
        case .none: return "No grouping"
        }
    }

    func key(_ i: JiraIssue) -> String {
        switch self {
        case .project: return i.project
        case .status: return i.status ?? "No status"
        case .type: return i.type ?? "No type"
        case .priority: return i.priority ?? "No priority"
        case .none: return "All"
        }
    }
}
