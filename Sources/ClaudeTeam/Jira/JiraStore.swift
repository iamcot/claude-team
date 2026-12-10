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

    static let showResolvedKey = "claudeteam.jira.showResolved"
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
    @Published var showResolved = UserDefaults.standard.bool(forKey: JiraStore.showResolvedKey) {
        didSet {
            UserDefaults.standard.set(showResolved, forKey: Self.showResolvedKey)
            if signedIn { refresh() }
        }
    }

    // Sprint board
    @Published private(set) var board: JiraBoard? = JiraStore.savedBoard()
    @Published private(set) var boardPhase: Phase = .idle
    @Published private(set) var boardResults: [JiraBoard]?
    @Published private(set) var searchingBoards = false
    @Published private(set) var sprints: [JiraSprint] = []
    @Published private(set) var sprint: JiraSprint?
    @Published private(set) var sprintIssues: [JiraIssue] = []
    @Published private(set) var sprintRaw: String?
    @Published private(set) var boardLoadedAt: Date?

    // Issue detail (sheet)
    @Published var detailKey: String?
    @Published private(set) var detail: JiraIssueDetail?
    @Published private(set) var detailError: String?

    let client = JiraClient()
    private var task: Task<Void, Never>?
    private var boardTask: Task<Void, Never>?
    private var detailTask: Task<Void, Never>?

    var serverHost: String { client.server.host ?? client.server.absoluteString }

    /// The user's name as Jira shows it, learned from the assignee of their own issues ("Only mine" on the board).
    var myName: String? { issues.lazy.compactMap(\.assignee).first }

    /// Project keys of the user's issues, offered as board searches.
    var myProjects: [String] {
        var seen: [String] = []
        for i in issues where !seen.contains(i.project) { seen.append(i.project) }
        return seen
    }

    init() {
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
        let jql = showResolved ? JiraClient.allAssignedJQL : JiraClient.assignedJQL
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
                let r = try await client.sprintIssues(sprintId: s.id)
                guard !Task.isCancelled else { return }
                sprintIssues = r.issues
                sprintRaw = r.rawText
                boardLoadedAt = Date()
                boardPhase = .idle
            } catch is CancellationError {
            } catch {
                guard !Task.isCancelled else { return }
                failure(error) { boardPhase = $0 }
            }
        }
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
