import AppKit
import Combine
import SwiftUI
import Foundation
import UniformTypeIdentifiers
import ClaudeTeamCore

/// Quy tắc "Luôn cho phép" theo project, giữ trong bộ nhớ (đọc từ socket thread) và ghi DB trên main.
final class RuleBook: @unchecked Sendable {
    private let lock = NSLock()
    private var byProject: [String: [ToolRule]] = [:]

    func set(projectId: String, rules: [ToolRule]) {
        lock.lock(); byProject[projectId] = rules; lock.unlock()
    }

    func rules(projectId: String) -> [ToolRule] {
        lock.lock(); defer { lock.unlock() }
        return byProject[projectId] ?? []
    }

    /// Thêm vào bộ nhớ; trả true nếu là quy tắc mới.
    private var autoFolders: [String: String] = [:]

    /// Project folder when "allow without asking" is on for the project, else nil.
    func setAutoApprove(projectId: String, folder: String?) {
        lock.lock(); autoFolders[projectId] = folder; lock.unlock()
    }

    func autoApproveFolder(projectId: String) -> String? {
        lock.lock(); defer { lock.unlock() }
        return autoFolders[projectId]
    }

    func add(projectId: String, rule: ToolRule) -> Bool {
        lock.lock(); defer { lock.unlock() }
        var list = byProject[projectId] ?? []
        guard !list.contains(rule) else { return false }
        list.append(rule)
        byProject[projectId] = list
        return true
    }
}

enum InspectorTab: Hashable {
    case threads, context
    case file(URL)
    case code(CodeTarget)
    /// Jira issues assigned to the user (company Jira MCP server, read-only).
    case jira
    /// The company wiki (SAP EKX knowledge graph).
    case ekx
    /// One incident (root-cause investigation) of the open project, by id.
    case incident(String)
}

/// Ask a code panel to open a file (sidebar explorer click). `token` makes each click a new request.
struct CodeOpenRequest: Equatable {
    let target: CodeTarget
    let path: String
    var diff = false
    /// Line to show and select (Incident tab: code a thread pointed to).
    var line: Int? = nil
    let token = UUID()
}

/// Ask to show a file's own tab. `token` makes each click a new request (the canvas scrolls to its window).
struct FileOpenRequest: Equatable {
    let url: URL
    let token = UUID()
}

/// A Monaco code panel: a folder, and for a thread's worktree the project folder it forked from (diff base).
struct CodeTarget: Hashable {
    let root: String
    let title: String
    let diffAgainst: String?
}

/// Trạng thái app ở M1: một project, một orchestrator.
@MainActor
final class AppModel: ObservableObject {
    @Published private(set) var project: Project?
    @Published private(set) var session: ChatSession?
    /// Lỗi khiến app không chạy được (DB, socket, không thấy claude…), kèm gợi ý sửa.
    @Published private(set) var setupError: String?
    @Published private(set) var claudePath: String?
    @Published private(set) var projectList: [Project] = []
    /// "Always allow" rules of the current project (Context tab).
    @Published private(set) var rules: [ToolRule] = []
    /// Right column.
    @Published var showInspector = true
    /// Image viewer over the window (thumbnail click).
    @Published var imageViewer: ImageViewerState?
    /// Bottom terminal panel (⌃`).
    @Published var showTerminal = false
    /// ⌘P: the file search box (needs an open project).
    @Published var showQuickOpen = false
    let terminals = TerminalStore()
    @Published var inspectorTab: InspectorTab = .threads
    /// Jira page (global, not per project): its tab stays in the right panel until closed.
    let jira = JiraStore()
    @Published private(set) var jiraOpen = false
    /// Built-in browser for testing web apps (glass canvas window). Tabs stay alive when the window is closed.
    let web = WebBrowserStore()
    @Published private(set) var webOpen = false
    func openWeb() { webOpen = true }
    func closeWeb() { webOpen = false }
    /// Company wiki search (SAP EKX). Global like Jira: stays open when the project changes.
    let ekx = EKXStore()
    let ekxChats = EKXChatStore()
    @Published private(set) var ekxOpen = false
    /// Goes up with every request to show the window, so the canvas scrolls to it when it is already open.
    @Published private(set) var ekxShown = 0
    private var jiraThreadsSub: AnyCancellable?
    @Published private(set) var openFiles: [URL] = []
    @Published private(set) var fileOpenRequest: FileOpenRequest?
    @Published private(set) var openCode: [CodeTarget] = []
    @Published private(set) var codeOpenRequest: CodeOpenRequest?
    /// Changed files of the project folder (git), shown in the sidebar above Files.
    @Published private(set) var projectChanges: [CodeWorkspace.Change] = []
    /// Changed files that are fully staged (`git add`).
    @Published private(set) var projectStaged: Set<String> = []
    private var changesTimer: Timer?
    private let changesQueue = DispatchQueue(label: "claudeteam.changes", qos: .userInitiated)
    private var changesBusy = false
    /// Goes up with every stage/unstage click, so a read that started before it is dropped.
    private var stageGeneration = 0
    /// Left column shown (the header leaves room for the window buttons when it is hidden).
    @Published var columnVisibility: NavigationSplitViewVisibility = .all
    /// Child threads of the current project.
    @Published private(set) var threadManager: ThreadManager?
    /// Running projects: each keeps its orchestrator and threads while another project is shown.
    private var runtimes: [String: ProjectRuntime] = [:]
    /// Threads waiting for the user, per project (sidebar badge).
    @Published private(set) var needsYouByProject: [String: Int] = [:]
    /// Thread opened in the right column (nil = thread list).
    @Published var selectedThreadId: String?
    /// The right panel takes the whole detail area (orchestrator chat hidden).
    @Published var threadExpanded = false

    let notifier: Notifier

    let broker: PermissionBroker
    private let router: AppRouter
    private let ruleBook: RuleBook
    private let directory: ThreadDirectory
    private var threadStore: ThreadStore?
    private var db: Database?
    private var projects: ProjectStore?
    private var permissions: PermissionStore?
    private var usageStore: UsageStore?
    private var incidentStore: IncidentStore?
    /// Incidents of the open project (sidebar list, Incident tab).
    @Published private(set) var incidentManager: IncidentManager?
    /// Incident tabs open in the right panel.
    @Published private(set) var openIncidents: [String] = []
    /// Stored cost and tokens of the current project, per thread id (the orchestrator has its own id).
    @Published private(set) var usageByThread: [String: UsageTotals] = [:]
    private var server: AppSocketServer?

    /// ⌘W on a Code tab: the panel closes its active editor tab (object: the `CodeTarget`).
    static let closeTabNotification = Notification.Name("claudeteam.closeCodeTab")
    private var keyMonitor: Any?

    static let claudePathKey = "claudeteam.claudePath"
    nonisolated static let codexPathKey = "claudeteam.codexPath"
    static let lastProjectKey = "claudeteam.lastProjectId"
    static let defaultModelKey = "claudeteam.defaultModel"
    static let maxThreadsKey = "claudeteam.maxThreads"
    static let idleMinutesKey = "claudeteam.idleMinutes"
    static let autoResumeKey = "claudeteam.autoResume"
    static let notificationsKey = "claudeteam.notifications"
    static let handoffTokensKey = "claudeteam.handoffTokens"
    static let chromeEnabledKey = "claudeteam.chromeDevTools"
    /// Empty = connect to the running Chrome with `--autoConnect`; else a `--browserUrl` such as http://127.0.0.1:9222.
    nonisolated static let chromeURLKey = "claudeteam.chromeDevToolsURL"
    /// How threads reach Chrome: `claude` (Chrome just for Claude, started by the app, default), `mine` (my running
    /// Chrome via `--autoConnect`, Chrome asks each time) or `url` (the Browser URL setting).
    nonisolated static let chromeModeKey = "claudeteam.chromeMode"
    /// Every team's repositories, one per line ("SCT: ~/code/sct" or a repository URL), for incident investigations.
    nonisolated static let otherCodeKey = "claudeteam.otherCode"
    /// Labels for classifying incidents (KPI), one field per line; see `IncidentScheme`.
    /// Glass canvas view (threads as cards on a dark canvas) instead of the classic three columns.
    static let glassCanvasKey = "claudeteam.glassCanvas"
    static let incidentSchemeKey = "claudeteam.incidentScheme"

    static var incidentScheme: IncidentScheme {
        IncidentScheme(text: UserDefaults.standard.string(forKey: incidentSchemeKey) ?? IncidentScheme.defaultText)
    }

    nonisolated static var chromeMode: String {
        if let m = UserDefaults.standard.string(forKey: chromeModeKey) { return m }
        let url = UserDefaults.standard.string(forKey: chromeURLKey) ?? ""
        return url.trimmingCharacters(in: .whitespaces).isEmpty ? "claude" : "url"
    }

    /// Chrome DevTools MCP for sessions that start now (read on every launch, so the Settings toggle needs no restart
    /// of the app: it applies to the next process of each thread). nil = off, or Node's `npx` was not found.
    static func chromeConfig() -> ChromeDevToolsConfig? {
        guard UserDefaults.standard.bool(forKey: chromeEnabledKey), let npx = ChromeDevToolsConfig.findNpx() else { return nil }
        switch chromeMode {
        case "mine":
            return ChromeDevToolsConfig(npxPath: npx, browserURL: nil)
        case "url":
            return ChromeDevToolsConfig(npxPath: npx, browserURL: UserDefaults.standard.string(forKey: chromeURLKey))
        default:
            // Claude's own Chrome: started in the background when a session starts and it is not running yet.
            ClaudeChrome.start(bringToFront: false)
            return ChromeDevToolsConfig(npxPath: npx, browserURL: ClaudeChrome.browserURL)
        }
    }

    private static func intSetting(_ key: String, _ fallback: Int) -> Int {
        UserDefaults.standard.object(forKey: key) as? Int ?? fallback
    }

    init() {
        notifier = Notifier()
        let book = RuleBook()
        ruleBook = book
        let dir = ThreadDirectory()
        directory = dir
        broker = PermissionBroker(
            rules: { threadId in
                guard let pid = dir.projectId(of: threadId) else { return [] }
                return book.rules(projectId: pid)
            },
            saveRule: { threadId, rule in
                guard let pid = dir.projectId(of: threadId) else { return }
                guard book.add(projectId: pid, rule: rule) else { return }
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { AppModel.current?.persistRule(projectId: pid, rule: rule) }
                }
            },
            policy: { threadId, toolName, input in dir.policy(threadId: threadId, toolName: toolName, input: input) },
            autoAllow: { threadId, toolName, input in
                guard let pid = dir.projectId(of: threadId), let folder = book.autoApproveFolder(projectId: pid) else { return false }
                return AutoApprove.allows(toolName: toolName, input: input, folder: folder)
            })
        let brokerForTools = broker
        router = AppRouter(broker: broker, threadTools: { method, params, threadId in
            if method == "jira_read" { return await AppModel.jiraRead(params) }
            if method == "jira_write" { return await AppModel.jiraWrite(params) }
            if method == "ekx_read" { return await AppModel.ekxRead(params, threadId: threadId) }
            if method == "terminal" { return await AppModel.terminalTool(params, threadId: threadId, broker: brokerForTools) }
            if method == "browser" { return await AppModel.browserTool(params, threadId: threadId, broker: brokerForTools) }
            return await MainActor.run { AppModel.current?.handleThreadTool(method, params, threadId) }
        })
        AppModel.current = self

        broker.onAsk = { ask in
            DispatchQueue.main.async { MainActor.assumeIsolated { AppModel.current?.show(ask) } }
        }
        broker.onResolved = { ask, outcome in
            DispatchQueue.main.async { MainActor.assumeIsolated { AppModel.current?.resolve(ask, outcome) } }
        }
        notifier.onOpenThread = { [weak self] pid, tid in
            guard let self else { return }
            if self.project?.id != pid, let p = self.projectList.first(where: { $0.id == pid }) { self.open(p) }
            self.openThread(tid)
        }
        notifier.setUp()
        installCloseTabShortcut()
        bindJira()
        ekxChats.context = { [weak self] in
            guard let self, let claude = self.claudePath, let mcp = self.mcpBinaryPath, let srv = self.server else { return nil }
            return LaunchContext(claudePath: claude, mcpBinaryPath: mcp, socketPath: srv.socketPath, token: srv.token)
        }
        bootstrap()
    }

    /// Một app chỉ có một AppModel; callback từ queue khác tìm lại qua đây.
    static weak var current: AppModel?

    // MARK: - Khởi động

    private func bootstrap() {
        DiagLog.shared.log("app start \(AppModel.versionString)")
        do {
            let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claudeteam", isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            let db = try openAppDatabase()
            self.db = db
            projects = ProjectStore(db: db)
            threadStore = ThreadStore(db: db)
            permissions = PermissionStore(db: db)
            usageStore = UsageStore(db: db)
            incidentStore = IncidentStore(db: db)
        } catch {
            setupError = "Could not open ~/.claudeteam/app.db: \(error)"
            return
        }
        // claude processes left from a previous run (the app quit before they stopped, or crashed): stop them,
        // so a thread the app shows as interrupted is not still editing files in the background.
        ProcessRegistry.directory = AppSocketPaths.defaultRunDirectory.appendingPathComponent("pids", isDirectory: true)
        let orphans = ProcessRegistry.reapAll()
        if !orphans.isEmpty { DiagLog.shared.log("stopped \(orphans.count) claude process(es) left from the last run: \(orphans)") }
        do {
            let srv = AppSocketServer(dispatcher: router.dispatcher)
            try srv.start()
            server = srv
        } catch {
            setupError = "Could not open socket ~/.claudeteam/run/app.sock: \(error.localizedDescription)"
            return
        }
        locateClaude()
        reloadProjects()
        let last = UserDefaults.standard.string(forKey: Self.lastProjectKey)
        if let p = projectList.first(where: { $0.id == last }) ?? projectList.last {
            open(p)
        }
    }

    func locateClaude() {
        claudePath = ClaudeLocator.find(setting: UserDefaults.standard.string(forKey: Self.claudePathKey))
    }

    /// `codex` binary for Codex threads (setting, then the usual install places). Looked up at each spawn and turn,
    /// so installing codex or changing the setting needs no restart.
    nonisolated static func codexPath() -> String? {
        CodexLocator.find(setting: UserDefaults.standard.string(forKey: codexPathKey))
    }

    /// `claudeteam-mcp` nằm cạnh file chạy của app (cùng thư mục build, hoặc Contents/MacOS trong .app).
    var mcpBinaryPath: String? {
        guard let dir = Bundle.main.executableURL?.deletingLastPathComponent() else { return nil }
        let p = dir.appendingPathComponent("claudeteam-mcp").path
        return FileManager.default.isExecutableFile(atPath: p) ? p : nil
    }

    // MARK: - Project

    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose"
        panel.message = "Choose the project folder (repository)"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let model = UserDefaults.standard.string(forKey: Self.defaultModelKey) ?? ModelChoice.defaultAlias
        let p = Project(name: url.lastPathComponent, folder: url.path, model: model)
        do {
            try projects?.insert(p)
            reloadProjects()
        } catch {
            setupError = "Could not save the project: \(error)"
            return
        }
        open(p)
    }

    /// Project whose settings sheet is open.
    @Published var settingsProject: Project?

    func renameProject(_ id: String, to name: String) {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty else { return }
        try? projects?.rename(id: id, name: n)
        reloadProjects()
        if project?.id == id { project = projectList.first { $0.id == id } }
    }

    func setProjectModel(_ id: String, _ model: String?) {
        if let rt = runtimes[id] {
            rt.session.changeModel(model)  // saves through onModelChange
        } else {
            try? projects?.setModel(id: id, model: model)
            reloadProjects()
        }
    }

    func confirmRemoveProject(_ p: Project) {
        let alert = NSAlert()
        alert.messageText = "Remove “\(p.name)” from ClaudeTeam?"
        alert.informativeText = "Its orchestrator and threads stop and disappear from the app. The folder, worktrees, branches and notes stay on disk."
        alert.addButton(withTitle: "Remove")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        // After the menu that opened the alert has closed: removing its row while it is still tracking can crash.
        DispatchQueue.main.async { MainActor.assumeIsolated { AppModel.current?.removeProject(p.id) } }
    }

    /// Removes the project from the app only: its folder, worktrees, branches and notes stay on disk.
    /// Two steps (crash 2026-12-07 inside SwiftUI's chat layout): first take the project off screen, then on the next
    /// run-loop pass stop its sessions, delete it and show another one. Stopping a session changes its chat items, and
    /// doing that while the same update swaps the chat view out crashed in LazyVStack layout.
    func removeProject(_ id: String) {
        DiagLog.shared.log("remove project \(id)")
        let shown = project?.id == id
        if shown {
            changesTimer?.invalidate()
            changesTimer = nil
            project = nil
            session = nil
            threadManager = nil
            incidentManager = nil
            openIncidents = []
            selectedThreadId = nil
            threadExpanded = false
            inspectorTab = .threads
            openFiles = []
            openCode = []
            projectChanges = []
            projectStaged = []
            usageByThread = [:]
        }
        DispatchQueue.main.async { MainActor.assumeIsolated { AppModel.current?.finishRemoving(id, openNext: shown) } }
    }

    private func finishRemoving(_ id: String, openNext: Bool) {
        if let rt = runtimes.removeValue(forKey: id) {
            rt.session.stop()
            rt.threads.stopAll()
        }
        try? projects?.delete(id: id)
        needsYouByProject[id] = nil
        reloadProjects()
        if openNext, project == nil, let next = projectList.last { open(next) }
    }

    func reloadProjects() {
        projectList = (try? projects?.list()) ?? []
        // Rules and "allow without asking" for every project, not only the open one:
        // threads of projects in the background ask too.
        for p in projectList { loadRules(projectId: p.id) }
    }

    func open(_ p: Project) {
        if session != nil && project?.id == p.id { return }
        // Other projects keep running (their orchestrator and threads); only the view switches.
        selectedThreadId = nil
        threadExpanded = false
        project = p
        openFiles = []
        openCode = []
        // Incident tabs stay: incidents are app-wide.
        projectChanges = []
        projectStaged = []
        startChangesWatch(folder: p.folder)
        inspectorTab = .threads
        UserDefaults.standard.set(p.id, forKey: Self.lastProjectKey)
        loadRules(projectId: p.id)
        reloadUsage()

        if let rt = runtimes[p.id] {
            session = rt.session
            threadManager = rt.threads
            incidentManager = rt.incidents
            return
        }
        guard let claude = claudePath else {
            session = nil
            threadManager = nil
            incidentManager = nil
            return
        }
        guard let mcp = mcpBinaryPath, let srv = server else {
            setupError = "claudeteam-mcp was not found next to the app executable. Run scripts/run.sh to build both."
            return
        }
        guard let rt = makeRuntime(p, LaunchContext(claudePath: claude, mcpBinaryPath: mcp,
                                                    socketPath: srv.socketPath, token: srv.token)) else { return }
        runtimes[p.id] = rt
        session = rt.session
        threadManager = rt.threads
        incidentManager = rt.incidents
        applyThreadSettings()
        if UserDefaults.standard.bool(forKey: Self.autoResumeKey) { rt.threads.resumeInterrupted() }
    }

    /// Orchestrator session, threads, memory and handoff of one project.
    private func makeRuntime(_ p: Project, _ ctx: LaunchContext) -> ProjectRuntime? {
        guard let store = threadStore, let iStore = incidentStore else { return nil }
        let pid = p.id
        let memory = ProjectMemory(projectId: pid)
        let role = { Prompts.orchestratorRole + "\n\n" + memory.roleAddendum() }
        let history = p.orchestratorSessionId.map { TranscriptLoader.load(sessionId: $0) } ?? []
        let usage = usageStore
        let baseline: (String) -> Double = { sid in (try? usage?.lastCumulative(sessionId: sid)) ?? 0 }
        let s = ChatSession(threadId: ThreadIdentity.orchestrator(projectId: pid),
                            sessionId: p.orchestratorSessionId, model: p.model,
                            rolePrompt: role(), history: history,
                            costBaseline: p.orchestratorSessionId.map(baseline) ?? 0) { [weak self] model in
            let current = self?.projectList.first(where: { $0.id == pid }) ?? p
            var c = ctx; c.chrome = AppModel.chromeConfig()
            return SessionFactory.orchestrator(c, project: current, model: model)
        }
        s.onSessionId = { [weak self] sid in
            try? self?.projects?.setOrchestratorSession(id: pid, sessionId: sid)
        }
        s.onModelChange = { [weak self] m in
            try? self?.projects?.setModel(id: pid, model: m)
            if var cur = self?.project, cur.id == pid { cur.model = m; self?.project = cur }
            self?.reloadProjects()
        }
        let broker = self.broker
        let tid = s.threadId
        s.onTurnAborted = { broker.cancelAll(threadId: tid) }
        s.onUsage = { [weak self] sample in self?.recordUsage(projectId: pid, threadId: tid, sample) }

        let m = ThreadManager(project: p, store: store, directory: directory) { thread, model in
            if thread.engine == .codex {
                // Not found (uninstalled since the spawn): the launch fails with a "Could not start codex" notice.
                return SessionFactory.codexChild(ctx, codexPath: AppModel.codexPath() ?? "codex (not found)",
                                                 project: p, thread: thread, model: model)
            }
            var c = ctx; c.chrome = AppModel.chromeConfig()
            return SessionFactory.child(c, project: p, thread: thread, model: model,
                                        askBeforeEdits: ProjectPrefs.askBeforeEdits(pid))
        }
        m.defaultEngine = { ProjectPrefs.threadEngine(pid) }
        m.codexAvailable = { AppModel.codexPath() != nil }
        // Cross-engine review of each work thread's code changes (Review.swift); criteria are notes the user can edit.
        m.autoReview = { ProjectPrefs.autoReview(pid) }
        m.reviewCriteria = { memory.reviewCriteria($0) }
        m.userTextSample = { [weak s] in s?.items.last(where: { $0.kind == .user })?.text }
        m.reviewStore = ReviewStore(projectId: pid)
        m.onReport = { [weak s] raw, attributes, body in
            s?.deliverReport(raw: raw, attributes: attributes, body: body)
        }
        m.costBaseline = baseline
        m.onSessionCreated = { [weak self] child in
            let cid = child.threadId
            child.onTurnAborted = { broker.cancelAll(threadId: cid) }
            // Codex threads: codex's approval requests go through the same broker (rules, auto-approve, cards).
            child.approvalHandler = { tool, input in
                await broker.ask(threadId: cid, toolName: tool, input: input)["behavior"]?.stringValue == "allow"
            }
            child.onUsage = { sample in self?.recordUsage(projectId: pid, threadId: cid, sample) }
        }
        let notifier = self.notifier
        m.onStatusChange = { [weak self, weak m] t in
            // Review threads are hidden helpers: their result reaches the user with the reviewed thread's report
            // (they still notify when they wait for an approval).
            if m?.isReviewer(t.id) != true || t.status == .needsYou { notifier.threadChanged(t, projectName: p.name) }
            if let m { self?.needsYouByProject[pid] = m.needsYouCount }
        }
        needsYouByProject[pid] = m.needsYouCount
        m.onSpawn = { [weak self] t in
            // Open the new thread when its project is shown and the panel is on the thread list (no thread open).
            guard let self, self.project?.id == pid, self.selectedThreadId == nil,
                  self.inspectorTab == .threads || !self.showInspector else { return }
            self.openThread(t.id)
        }

        let handoff = OrchestratorHandoff(session: s, memory: memory, role: role) { [weak m] in
            (m?.threads ?? []).filter { $0.status != .done }.map { t in
                "- \(t.title) (thread_id \(t.id), \(t.status.rawValue))" + (t.lastSummary.map { ": \($0)" } ?? "")
            }.joined(separator: "\n")
        }
        handoff.threshold = max(20_000, Self.intSetting(Self.handoffTokensKey, 150_000))
        handoff.attach()
        return ProjectRuntime(session: s, threads: m, memory: memory, handoff: handoff,
                              incidents: sharedIncidents(iStore, defaultProject: pid))
    }

    /// One incident list for the whole app (every project's runtime uses it), so switching projects keeps it.
    private var incidentsAllProjects: IncidentManager?
    private func sharedIncidents(_ store: IncidentStore, defaultProject: String) -> IncidentManager {
        if let m = incidentsAllProjects { return m }
        let m = IncidentManager(projectId: defaultProject, store: store)
        incidentsAllProjects = m
        return m
    }

    // MARK: - Diagnostics

    static var versionString: String {
        let info = Bundle.main.infoDictionary
        let v = info?["CFBundleShortVersionString"] as? String ?? ClaudeTeamCore.version
        let sha = info?["ClaudeTeamGitSHA"] as? String
        return v + (sha.map { " (\($0))" } ?? "")
    }

    func diagnosticsContext(liveTurn: Bool) -> Diagnostics.Context {
        Diagnostics.Context(claudePath: claudePath, mcpPath: mcpBinaryPath, socketPath: server?.socketPath,
                            socketRunning: server != nil, databasePath: Schema.defaultPath,
                            monacoInstalled: MonacoAssets.directory != nil,
                            projectFolders: projectList.map(\.folder), liveTurn: liveTurn)
    }

    /// Zip on the Desktop with the check results, logs and settings (secrets masked, no chat content).
    func writeDiagnosticBundle(checks: [Diagnostics.Check]) {
        let report = Diagnostics.report(checks, appVersion: Self.versionString, build: nil)
        var settings: [String: String] = [:]
        for (k, v) in UserDefaults.standard.dictionaryRepresentation() where k.hasPrefix("claudeteam.") {
            settings[k] = "\(v)"
        }
        for k in ["HTTPS_PROXY", "HTTP_PROXY", "NO_PROXY", "https_proxy", "http_proxy", "ANTHROPIC_BASE_URL"] {
            if let v = ProcessInfo.processInfo.environment[k] { settings["env." + k] = v }
        }
        settings["projects"] = "\(projectList.count)"
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        let name = "ClaudeTeam-diagnostics-\(stamp)"
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(name, isDirectory: true)
        let desktop = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Desktop")
        let zip = desktop.appendingPathComponent(name + ".zip")
        do {
            try Diagnostics.writeBundle(to: tmp, report: report, settings: settings)
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
            p.arguments = ["-c", "-k", "--keepParent", tmp.path, zip.path]
            try p.run()
            p.waitUntilExit()
            try? FileManager.default.removeItem(at: tmp)
            guard p.terminationStatus == 0 else { throw WorktreeOps.Failure.git("ditto exited with \(p.terminationStatus)") }
            NSWorkspace.shared.activateFileViewerSelecting([zip])
        } catch {
            let a = NSAlert()
            a.messageText = "Could not create the diagnostic bundle"
            a.informativeText = "\(error)"
            a.runModal()
        }
    }

    // MARK: - Usage

    private func recordUsage(projectId: String, threadId: String, _ sample: UsageSample) {
        try? usageStore?.record(projectId: projectId, threadId: threadId, sample)
        if project?.id == projectId { reloadUsage() }
    }

    func reloadUsage() {
        guard let pid = project?.id else { usageByThread = [:]; return }
        usageByThread = (try? usageStore?.byThread(projectId: pid)) ?? [:]
    }

    /// Whole project (orchestrator + threads).
    var projectUsage: UsageTotals { usageByThread.values.reduce(UsageTotals(), +) }

    /// Every project, for Settings.
    func usageByProject() -> [String: UsageTotals] { (try? usageStore?.byProject()) ?? [:] }

    // MARK: - Worktree (thread header)

    /// Commit everything in the thread's worktree (message prompt, suggested from the title), then push its branch.
    func commitAndPush(_ t: ChatThread) {
        guard let w = t.worktreePath, let branch = t.branch else { return }
        let dirty = WorktreeOps.uncommitted(w)
        var typed: String?
        if !dirty.isEmpty {
            let alert = NSAlert()
            alert.messageText = "Commit and push “\(branch)”"
            alert.informativeText = "\(dirty.count) changed file(s) will be committed, then the branch is pushed."
            alert.addButton(withTitle: "Commit & Push")
            alert.addButton(withTitle: "Cancel")
            let field = NSTextField(string: t.title)
            field.frame = NSRect(x: 0, y: 0, width: 320, height: 24)
            alert.accessoryView = field
            alert.window.initialFirstResponder = field
            guard alert.runModal() == .alertFirstButtonReturn else { return }
            typed = field.stringValue
        }
        let message = typed
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result<Void, Error>(catching: {
                if let message { try WorktreeOps.commitAll(w, message: message) }
                try WorktreeOps.push(w, branch: branch)
            })
            DispatchQueue.main.async { MainActor.assumeIsolated {
                let alert = NSAlert()
                switch result {
                case .success:
                    alert.messageText = "Pushed “\(branch)”"
                    alert.informativeText = message == nil ? "There was nothing new to commit; the branch was pushed."
                                                           : "Committed and pushed."
                case .failure(let e):
                    alert.alertStyle = .warning
                    alert.messageText = "Commit & push failed"
                    alert.informativeText = "\(e)"
                }
                alert.runModal()
            } }
        }
    }

    /// Merge a thread's branch back into the branch it was created from (a feature branch, never main/master):
    /// commit what is left (message prompt), merge `--no-ff`, then offer to push the base and clean up. On a
    /// conflict nothing changes and the thread can be asked to merge the base into its branch and resolve it.
    func mergeBack(_ t: ChatThread) {
        guard let w = t.worktreePath, let branch = t.branch, let base = t.baseBranch,
              WorktreeOps.canMergeBack(into: base), let m = threadManager else { return }
        let repo = Git.topLevel(m.project.folder) ?? m.project.folder
        let dirty = WorktreeOps.uncommitted(w)
        let alert = NSAlert()
        alert.messageText = "Merge “\(t.title)” into \(base)?"
        alert.informativeText = (dirty.isEmpty ? "" : "\(dirty.count) changed file(s) are committed first with this message. ")
            + "Then \(branch) is merged into \(base) with a merge commit."
        alert.addButton(withTitle: "Merge")
        alert.addButton(withTitle: "Cancel")
        let field = NSTextField(string: t.title)
        field.frame = NSRect(x: 0, y: 0, width: 320, height: 24)
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let message = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? t.title : field.stringValue
        let tid = t.id
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result<WorktreeOps.MergeResult, Error>(catching: {
                if !dirty.isEmpty { try WorktreeOps.commitAll(w, message: message) }
                return try WorktreeOps.merge(branch, into: base, repo: repo, message: "Merge \(branch): \(message)")
            })
            DispatchQueue.main.async { MainActor.assumeIsolated {
                self.finishMerge(threadId: tid, branch: branch, base: base, repo: repo, worktree: w, result: result)
            } }
        }
    }

    private func finishMerge(threadId: String, branch: String, base: String, repo: String, worktree: String,
                             result: Result<WorktreeOps.MergeResult, Error>) {
        let alert = NSAlert()
        switch result {
        case .failure(let e):
            alert.alertStyle = .warning
            alert.messageText = "Merge failed"
            alert.informativeText = "\(e)"
            alert.runModal()
        case .success(.conflict(let files)):
            alert.alertStyle = .warning
            alert.messageText = "Conflicts with \(base)"
            alert.informativeText = "Nothing was merged. Conflicting files:\n" + files.prefix(10).joined(separator: "\n")
                + (files.count > 10 ? "\n…" : "")
                + "\n\nThe thread can merge \(base) into its branch and resolve them; then merge again."
            alert.addButton(withTitle: "Ask the Thread to Resolve")
            alert.addButton(withTitle: "Cancel")
            if alert.runModal() == .alertFirstButtonReturn {
                threadManager?.sendFromApp(threadId, "Merging your branch \(branch) into \(base) failed with conflicts in: "
                    + files.joined(separator: ", ") + ". Run `git merge \(base)` in your worktree, resolve the conflicts "
                    + "keeping both sides' intent, run any quick checks, and commit the merge (this commit is requested). "
                    + "Do not push. Then report what you changed.")
                selectedThreadId = threadId
            }
        case .success(.merged):
            alert.messageText = "Merged into \(base)"
            alert.informativeText = "Clean up: mark the thread done, remove its worktree and delete \(branch)."
            alert.addButton(withTitle: "Push \(base) and Clean Up")
            alert.addButton(withTitle: "Clean Up")
            alert.addButton(withTitle: "Keep Everything")
            let choice = alert.runModal()
            guard choice != .alertThirdButtonReturn, let m = threadManager else { return }
            do {
                if choice == .alertFirstButtonReturn { try WorktreeOps.push(repo, branch: base) }
                m.markDone(threadId)
                try WorktreeOps.remove(repo: repo, worktree: worktree, force: false)
                m.worktreeRemoved(threadId)
                openCode.filter { $0.root == worktree }.forEach(closeCode)
                try WorktreeOps.deleteBranch(branch, repo: repo)
                m.branchDeleted(threadId)
            } catch {
                let a = NSAlert()
                a.alertStyle = .warning
                a.messageText = "Clean up did not finish"
                a.informativeText = "\(error)"
                a.runModal()
            }
        }
    }

    /// Remove a finished thread's worktree (the branch stays). Warns when changes are not committed.
    func removeWorktree(_ t: ChatThread) {
        guard let w = t.worktreePath, let m = threadManager else { return }
        let dirty = WorktreeOps.uncommitted(w)
        let alert = NSAlert()
        alert.messageText = "Remove the worktree of “\(t.title)”?"
        if dirty.isEmpty {
            alert.informativeText = "The folder is deleted. The branch \(t.branch ?? "") and its commits stay in the repository."
        } else {
            alert.alertStyle = .critical
            alert.informativeText = "\(dirty.count) file(s) have changes that are not committed and will be lost:\n"
                + dirty.prefix(8).joined(separator: "\n") + (dirty.count > 8 ? "\n…" : "")
                + "\n\nThe branch \(t.branch ?? "") and its commits stay."
        }
        alert.addButton(withTitle: dirty.isEmpty ? "Remove Worktree" : "Discard Changes and Remove")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        do {
            try WorktreeOps.remove(repo: m.project.folder, worktree: w, force: !dirty.isEmpty)
            m.worktreeRemoved(t.id)
            openCode.filter { $0.root == w }.forEach(closeCode)
        } catch {
            let a = NSAlert()
            a.messageText = "Could not remove the worktree"
            a.informativeText = "\(error)"
            a.runModal()
        }
    }

    private func loadRules(projectId: String) {
        let list = ((try? permissions?.list(projectId: projectId)) ?? [])
            .filter { $0.decision == .allow }
            .compactMap { ToolRule(pattern: $0.toolPattern) }
        ruleBook.set(projectId: projectId, rules: list)
        refreshAutoApprove(projectId: projectId)
        if project?.id == projectId { rules = list }
    }

    /// Re-reads the project's "allow without asking" setting (Project Settings).
    func refreshAutoApprove(projectId: String) {
        let folder = projectList.first(where: { $0.id == projectId })?.folder ?? (project?.id == projectId ? project?.folder : nil)
        ruleBook.setAutoApprove(projectId: projectId, folder: ProjectPrefs.autoApprove(projectId) ? folder : nil)
    }

    func removeRule(_ rule: ToolRule) {
        guard let pid = project?.id else { return }
        try? permissions?.remove(projectId: pid, toolPattern: rule.pattern)
        loadRules(projectId: pid)
    }

    /// Open a file from the explorer in a tab of the right column.
    func openFile(_ url: URL) {
        // Documents and images have a tab of their own (Quick Look).
        if FilePreview.handles(url.path) { return showFile(url) }
        // With Monaco installed, files open in the project's Code tab (syntax colours, editing).
        if MonacoAssets.directory != nil, let p = project {
            // Files of linked folders open in the same Code tab as the project's own files.
            if let place = FolderLinks.locate(url.path, root: p.folder) {
                let title = place.root == p.folder ? "Code" : (place.root as NSString).lastPathComponent
                let target = CodeTarget(root: place.root, title: title, diffAgainst: nil)
                openCode(target)
                codeOpenRequest = CodeOpenRequest(target: target, path: place.relative)
                return
            }
        }
        showFile(url)
    }

    /// Shows a file in a tab of its own: documents and images as a preview, anything else as read-only text.
    func showFile(_ url: URL) {
        if !openFiles.contains(url) { openFiles.append(url) }
        inspectorTab = .file(url)
        showInspector = true
        fileOpenRequest = FileOpenRequest(url: url)
    }

    /// Code editor of the project folder.
    func openProjectCode() {
        guard let p = project else { return }
        openCode(CodeTarget(root: p.folder, title: "Code", diffAgainst: nil))
    }

    /// Code editor of a thread: its worktree with changes against the project, or the project folder.
    func openThreadCode(_ t: ChatThread) {
        guard let p = project else { return }
        if let w = t.worktreePath {
            openCode(CodeTarget(root: w, title: t.title, diffAgainst: p.folder))
        } else {
            openProjectCode()
        }
    }

    func openCode(_ target: CodeTarget) {
        if !openCode.contains(target) { openCode.append(target) }
        inspectorTab = .code(target)
        showInspector = true
    }

    func closeCode(_ target: CodeTarget) {
        openCode.removeAll { $0 == target }
        if inspectorTab == .code(target) { inspectorTab = fallbackTab }
    }

    /// Tab shown when the current one closes.
    private var fallbackTab: InspectorTab {
        openCode.last.map { .code($0) } ?? openFiles.last.map { .file($0) } ?? openIncidents.last.map { .incident($0) } ?? .threads
    }

    /// Code a thread pointed to (Incident tab): opens the file at that line. `file` may be absolute, or relative to the
    /// project folder, a thread's worktree, any project's folder, or a folder of "Code of other teams" (also one level
    /// down, for a folder holding many repositories, and repositories cloned to ~/.claudeteam/repos). When nothing
    /// matches the path as given, files whose path ends with it are searched for.
    func openCodeAt(file: String, line: Int?) {
        let roots = codeRoots()
        guard let hit = Self.resolveCode(file, roots: roots) else {
            let alert = NSAlert()
            alert.messageText = "File not found"
            alert.informativeText = "\(file) is not in the project folder, the threads' worktrees or the code of other teams (Settings ▸ General ▸ Code of other teams, Project Settings ▸ Code of other systems). Add the folder of that repository there and try again."
            alert.runModal()
            return
        }
        if FilePreview.handles(hit.absolute) { return showFile(URL(fileURLWithPath: hit.absolute)) }
        let place = FolderLinks.locate(hit.absolute, root: hit.root) ?? (root: hit.root, relative: hit.relative)
        let root = place.root
        if MonacoAssets.directory != nil {
            let isProject = project.map { URL(fileURLWithPath: $0.folder).standardizedFileURL.path == root } ?? false
            let target = CodeTarget(root: root, title: isProject ? "Code" : (root as NSString).lastPathComponent, diffAgainst: nil)
            openCode(target)
            codeOpenRequest = CodeOpenRequest(target: target, path: place.relative, line: line)
        } else {
            showFile(URL(fileURLWithPath: hit.absolute))
        }
    }

    /// Folders code paths are looked up in, most likely first.
    private func codeRoots() -> [String] {
        var out: [String] = []
        if let p = project { out.append(p.folder) }
        out += (threadManager?.threads ?? []).compactMap(\.worktreePath)
        out += Self.otherCodeFolders(ProjectPrefs.allOtherCode(project?.id ?? ""))
        out += projectList.map(\.folder)
        out.append((NSHomeDirectory() as NSString).appendingPathComponent(".claudeteam/repos"))
        var seen = Set<String>()
        return out.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath).standardizedFileURL.path }
            .filter { seen.insert($0).inserted }
    }

    /// Local folders in "Code of other teams" lines ("SCT: ~/code/sct", "~/code/sct", a repository URL → its clone in
    /// ~/.claudeteam/repos/<name>).
    static func otherCodeFolders(_ text: String) -> [String] {
        text.split(separator: "\n").compactMap { raw in
            var l = raw.trimmingCharacters(in: .whitespaces)
            guard !l.isEmpty, !l.hasPrefix("#") else { return nil }
            if let r = l.range(of: "://") ?? l.range(of: "git@") {
                let url = String(l[l.index(r.lowerBound, offsetBy: 0)...]).split(separator: " ").first.map(String.init) ?? ""
                var name = (url as NSString).lastPathComponent
                if name.hasSuffix(".git") { name = String(name.dropLast(4)) }
                return name.isEmpty ? nil : (NSHomeDirectory() as NSString).appendingPathComponent(".claudeteam/repos/\(name)")
            }
            if let c = l.range(of: ": ") { l = String(l[c.upperBound...]).trimmingCharacters(in: .whitespaces) }
            guard l.hasPrefix("/") || l.hasPrefix("~") else { return nil }
            return (l as NSString).expandingTildeInPath
        }
    }

    /// Where `file` is: (folder shown as the code tab's root, path inside it, absolute path).
    static func resolveCode(_ file: String, roots: [String]) -> (root: String, relative: String, absolute: String)? {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        func isFile(_ p: String) -> Bool { fm.fileExists(atPath: p, isDirectory: &isDir) && !isDir.boolValue }
        /// The repository holding a file: the nearest folder with .git, else its folder.
        func repoRoot(of abs: String) -> String {
            var dir = (abs as NSString).deletingLastPathComponent
            while dir != "/" && !dir.isEmpty {
                if fm.fileExists(atPath: (dir as NSString).appendingPathComponent(".git")) { return dir }
                dir = (dir as NSString).deletingLastPathComponent
            }
            return (abs as NSString).deletingLastPathComponent
        }
        func hit(_ abs: String, under root: String?) -> (String, String, String) {
            let r = root ?? repoRoot(of: abs)
            return (r, String(abs.dropFirst(r.count + 1)), abs)
        }
        var f = (file as NSString).expandingTildeInPath
        if f.hasPrefix("/") {
            let abs = URL(fileURLWithPath: f).standardizedFileURL.path
            if isFile(abs) { return hit(abs, under: nil) }
            f = String(f.drop(while: { $0 == "/" }))  // an absolute path from another machine: try its tail below
        }
        if f.hasPrefix("./") { f = String(f.dropFirst(2)) }
        // As given, under each root and one level down (a folder of many repositories).
        for root in roots {
            let abs = (root as NSString).appendingPathComponent(f)
            if isFile(abs) { return hit(abs, under: root) }
        }
        for root in roots {
            guard let kids = try? fm.contentsOfDirectory(atPath: root) else { continue }
            for k in kids where !k.hasPrefix(".") {
                let sub = (root as NSString).appendingPathComponent(k)
                let abs = (sub as NSString).appendingPathComponent(f)
                if isFile(abs) { return hit(abs, under: sub) }
            }
        }
        // Search: a file whose path ends with the given one (at most two trailing parts if the path is long).
        let parts = f.split(separator: "/").map(String.init)
        guard let name = parts.last else { return nil }
        let tails = [parts.joined(separator: "/"), parts.suffix(3).joined(separator: "/"), parts.suffix(2).joined(separator: "/")]
        let skip: Set<String> = ["node_modules", ".git", "build", "dist", ".build", "target", "DerivedData", ".gradle", "vendor"]
        var budget = 60_000
        for root in roots {
            guard let e = fm.enumerator(at: URL(fileURLWithPath: root), includingPropertiesForKeys: [.isDirectoryKey],
                                        options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { continue }
            for case let u as URL in e {
                budget -= 1
                if budget <= 0 { return nil }
                if skip.contains(u.lastPathComponent) { e.skipDescendants(); continue }
                guard u.lastPathComponent == name else { continue }
                let p = u.standardizedFileURL.path
                if tails.contains(where: { p.hasSuffix("/" + $0) }), isFile(p) { return hit(p, under: nil) }
            }
        }
        return nil
    }

    /// ⌘W closes the current tab of the right panel (an editor tab inside Code, a file tab), never the window.
    private func installCloseTabShortcut() {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            guard mods == .command, event.charactersIgnoringModifiers?.lowercased() == "w",
                  event.window?.title == "ClaudeTeam" else { return event }  // main window only, not Settings
            MainActor.assumeIsolated { AppModel.current?.closeCurrentTab() }
            return nil
        }
    }

    func closeCurrentTab() {
        guard showInspector else { return }
        switch inspectorTab {
        case .code(let t): NotificationCenter.default.post(name: Self.closeTabNotification, object: t)
        case .file(let url): closeFile(url)
        case .jira: closeJira()
        case .ekx: closeEKX()
        case .incident(let id): closeIncident(id)
        case .threads, .context: break
        }
    }

    /// Sidebar Jira row: show the Jira tab in the right panel and load the list once.
    func openJira(_ mode: JiraStore.Mode? = nil) {
        if let mode { jira.mode = mode }
        jiraOpen = true
        inspectorTab = .jira
        showInspector = true
        jira.loadIfNeeded()
    }

    /// The EKX window (canvas) or tab (classic view).
    func openEKX() {
        ekxOpen = true
        ekxShown += 1
        inspectorTab = .ekx
        showInspector = true
        ekx.start()
    }

    func closeEKX() {
        ekxOpen = false
        ekxChats.stopIfIdle()
        if inspectorTab == .ekx { inspectorTab = fallbackTab }
    }

    /// The built-in browser only has a window in the canvas view; the classic view uses the default browser.
    func openWebPage(_ url: URL) {
        if UserDefaults.standard.bool(forKey: Self.glassCanvasKey) {
            web.add(url.absoluteString)
            openWeb()
        } else {
            NSWorkspace.shared.open(url)
        }
    }

    /// Jira tab → orchestrator of the open project: questions and "Work on this" go to its chat; threads whose
    /// title has an issue key show on that issue's card.
    private func bindJira() {
        jira.ask = { [weak self] text, display in
            guard let self, let s = self.session else { return false }
            s.send(text, display: display)
            self.threadExpanded = false
            return true
        }
        jira.canAsk = { [weak self] in self?.session != nil }
        jira.openThread = { [weak self] id in self?.openThread(id) }
        jira.investigate = { [weak self] issue, detail in self?.investigate(issue, detail: detail) ?? false }
        jiraThreadsSub = $threadManager
            .map { m -> AnyPublisher<[ChatThread], Never> in
                m.map { $0.$threads.eraseToAnyPublisher() } ?? Just([]).eraseToAnyPublisher()
            }
            .switchToLatest()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] threads in self?.jira.updateLinkedThreads(threads) }
    }

    // MARK: - Incidents

    func openIncident(_ id: String) {
        if !openIncidents.contains(id) { openIncidents.append(id) }
        inspectorTab = .incident(id)
        showInspector = true
    }

    /// "New Conversation" (orchestrator header): hands the orchestrator over to a fresh session now, keeping the
    /// summary and the open threads.
    var canStartNewConversation: Bool {
        guard let s = session, s.sessionId != nil, let id = project?.id, let rt = runtimes[id] else { return false }
        return !s.isBusy && !rt.handoff.isHandingOff
    }

    func startNewConversation() {
        guard canStartNewConversation, let id = project?.id else { return }
        runtimes[id]?.handoff.startNow()
    }

    func closeIncident(_ id: String) {
        openIncidents.removeAll { $0 == id }
        if inspectorTab == .incident(id) { inspectorTab = fallbackTab }
    }

    /// Jira "Investigate": opens the issue's incident (asks first when it was investigated before), then asks the
    /// orchestrator to find the cause. False when nothing was sent.
    func investigate(_ issue: JiraIssue, detail: JiraIssueDetail?) -> Bool {
        guard let m = incidentManager, let s = session else { return false }
        let source = Self.serviceNowRef(in: [issue.summary, detail?.description ?? ""].joined(separator: "\n"))
        let url = issue.url?.absoluteString
        var continuing = false
        let incident: Incident
        if let old = m.existing(jiraKey: issue.key) {
            let alert = NSAlert()
            alert.messageText = "\(issue.key) was investigated before"
            alert.informativeText = "Continue keeps what was found (\(old.data.steps.count) steps, \(old.data.hypotheses.count) guesses) and picks up from there. Start fresh begins a new investigation; the old one stays in the database."
            alert.addButton(withTitle: "Continue")
            alert.addButton(withTitle: "Start Fresh")
            alert.addButton(withTitle: "Cancel")
            switch alert.runModal() {
            case .alertFirstButtonReturn:
                incident = m.open(jiraKey: issue.key, title: issue.summary, source: source, jiraURL: url, projectId: project?.id).incident
                continuing = true
            case .alertSecondButtonReturn:
                incident = m.startFresh(jiraKey: issue.key, title: issue.summary, source: source, jiraURL: url, projectId: project?.id)
            default:
                return false
            }
        } else {
            incident = m.open(jiraKey: issue.key, title: issue.summary, source: source, jiraURL: url, projectId: project?.id).incident
        }
        let pid = project?.id ?? m.projectId
        let prompt = IncidentPrompts.investigate(incidentId: incident.id, jiraKey: issue.key,
                                                 ticket: JiraPrompts.issueContext(issue, detail: detail),
                                                 continuing: continuing,
                                                 otherCode: ProjectPrefs.allOtherCode(pid),
                                                 notesFolder: ProjectPrefs.notesFolder(pid))
        s.send(prompt, display: "\(continuing ? "Continue investigating" : "Investigate") \(issue.key): \(issue.summary)")
        threadExpanded = false
        openIncident(incident.id)
        return true
    }

    /// ServiceNow incident number (INC0012345) in the ticket text, shown as the incident's source.
    static func serviceNowRef(in text: String) -> String? {
        guard let r = text.range(of: #"\bINC\d{5,}\b"#, options: .regularExpression) else { return nil }
        return "ServiceNow \(text[r])"
    }

    /// Incident buttons that ask the orchestrator (Fix it, Post RCA, Draft a request).
    func askOrchestrator(_ prompt: String, display: String) {
        guard let s = session else { return }
        s.send(prompt, display: display)
        threadExpanded = false
    }

    /// Close Out: mark solved, then ask the orchestrator to classify it and write the firefighter note.
    func closeOut(_ i: Incident) {
        guard let m = incidentManager else { return }
        m.setStatus(i.id, .solved)
        let now = m.incident(i.id) ?? i
        askOrchestrator(IncidentPrompts.closeOut(now, scheme: Self.incidentScheme, notesFolder: ProjectPrefs.notesFolder(project?.id ?? i.projectId)),
                        display: "Close out \(i.shortName): labels and firefighter note")
    }

    /// Firefighter note: in the Code tab when it is inside the project folder, else the default app.
    func openNote(_ path: String) {
        let abs = (path as NSString).expandingTildeInPath
        if let p = project, abs.hasPrefix(URL(fileURLWithPath: p.folder).standardizedFileURL.path + "/") || !abs.hasPrefix("/") {
            openCodeAt(file: abs, line: nil)
        } else {
            NSWorkspace.shared.open(URL(fileURLWithPath: abs))
        }
    }

    func applyLabels(_ i: Incident) {
        let labels = Self.incidentScheme.labels(i.data.classification)
        guard !labels.isEmpty else { return }
        askOrchestrator(IncidentPrompts.applyLabels(i, labels: labels),
                        display: "Add labels to \(i.jiraKey ?? i.shortName): \(labels.joined(separator: ", "))")
    }

    /// All incidents (every project, hidden ones too) as CSV for KPI tracking.
    func exportIncidentsCSV() {
        guard let m = incidentManager else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "incidents.csv"
        panel.allowedContentTypes = [.commaSeparatedText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try Self.incidentScheme.csv(m.incidents).write(to: url, atomically: true, encoding: .utf8)
        } catch {
            let alert = NSAlert(error: error)
            alert.runModal()
        }
    }

    /// Jira page of an incident's ticket.
    func jiraURL(of i: Incident) -> URL? {
        if let u = i.data.jiraURL.flatMap(URL.init(string:)) { return u }
        guard let key = i.jiraKey, let base = jira.client.webBase else { return nil }
        return base.appendingPathComponent("browse").appendingPathComponent(key)
    }

    func confirmDeleteIncident(_ i: Incident) {
        let alert = NSAlert()
        alert.messageText = "Delete “\(i.shortName)” for good?"
        alert.informativeText = "Its findings are removed from the database. Threads it started stay. To only tidy the list, use Remove from List: investigating the same ticket again brings it back."
        alert.addButton(withTitle: "Delete")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let id = i.id
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                guard let app = AppModel.current else { return }
                app.closeIncident(id)
                app.incidentManager?.delete(id)
            }
        }
    }

    func hideIncident(_ i: Incident) {
        closeIncident(i.id)
        incidentManager?.setHidden(i.id, true)
    }

    func closeJira() {
        jiraOpen = false
        if inspectorTab == .jira { inspectorTab = fallbackTab }
    }

    /// Refresh `projectChanges` now and every 3 seconds (git runs off the main thread).
    private func startChangesWatch(folder: String) {
        changesTimer?.invalidate()
        refreshChanges(folder: folder, force: true)
        changesTimer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshChanges(folder: folder) }
        }
    }

    /// Reads changes and staged files. Without `force`, skipped while an earlier read is still running (big repos).
    private func refreshChanges(folder: String, force: Bool = false) {
        if changesBusy && !force { return }
        changesBusy = true
        let generation = stageGeneration
        changesQueue.async { [weak self] in
            let ws = CodeWorkspace(root: folder)
            let changes = ws.diffBase(against: nil).map { ws.changes(base: $0) } ?? []
            let staged = changes.isEmpty ? [] : ws.stagedPaths()
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.changesBusy = false
                    // Read before the latest + click: that click starts its own refresh.
                    guard self.project?.folder == folder, self.stageGeneration == generation else { return }
                    if self.projectChanges != changes { self.projectChanges = changes }
                    if self.projectStaged != staged { self.projectStaged = staged }
                }
            }
        }
    }

    /// + in the sidebar's Changes: `git add` these files, or take them out of the index again.
    /// The mark changes at once; git runs one command at a time, so quick clicks do not fight over the index lock.
    func setStaged(_ paths: [String], _ stage: Bool) {
        guard let folder = project?.folder else { return }
        let todo = paths.filter { projectStaged.contains($0) != stage }
        guard !todo.isEmpty else { return }
        stageGeneration += 1
        if stage { projectStaged.formUnion(todo) } else { projectStaged.subtract(todo) }
        changesQueue.async { [weak self] in
            var problem: String?
            do {
                let ws = CodeWorkspace(root: folder)
                if stage { try ws.stage(todo) } else { try ws.unstage(todo) }
            } catch { problem = "\(error)" }
            let failure = problem
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if self.project?.folder == folder { self.refreshChanges(folder: folder, force: true) }
                    if let failure {
                        let alert = NSAlert()
                        alert.messageText = stage ? "Could not stage the files" : "Could not unstage the files"
                        alert.informativeText = failure
                        alert.runModal()
                    }
                }
            }
        }
    }

    /// Sidebar Changes row: open the file as a diff in the project's Code tab.
    func openChange(_ c: CodeWorkspace.Change) {
        guard let p = project else { return }
        // A document has no text diff: show what it looks like now.
        if c.status != "D", FilePreview.handles(c.path) {
            return showFile(URL(fileURLWithPath: p.folder).appendingPathComponent(c.path))
        }
        let target = CodeTarget(root: p.folder, title: "Code", diffAgainst: nil)
        openCode(target)
        // New files open as plain files (a diff against nothing is one big green block); deleted ones as a diff.
        codeOpenRequest = CodeOpenRequest(target: target, path: c.path, diff: ["M", "R", "D"].contains(c.status))
    }

    func closeFile(_ url: URL) {
        openFiles.removeAll { $0 == url }
        if inspectorTab == .file(url) {
            inspectorTab = openFiles.last.map { .file($0) } ?? .threads
        }
    }

    func revealInFinder() {
        guard let p = project else { return }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: p.folder)])
    }

    func openInVSCode() {
        guard let p = project else { return }
        Self.openInVSCode(path: p.folder)
    }

    /// `code <path>` when the CLI is installed, else the vscode:// URL.
    static func openInVSCode(path: String) {
        if let cli = ExternalTools.vsCodeCLI() {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: cli)
            proc.arguments = [path]
            if (try? proc.run()) != nil { return }
        }
        if let url = ExternalTools.vsCodeURL(path: path) { NSWorkspace.shared.open(url) }
    }

    /// Open the thread in Terminal with `claude --resume`. If the app is still running that session, offer to stop
    /// it first: two processes on one session would interleave the transcript.
    func openInTerminal(_ t: ChatThread) {
        guard let claude = claudePath, let m = threadManager else { return }
        let session = m.existingSession(for: t.id)
        guard let sid = session?.sessionId ?? t.sessionId else { return }
        if let s = session, s.state.isRunning {
            let alert = NSAlert()
            alert.messageText = "“\(t.title)” is running in ClaudeTeam"
            alert.informativeText = "Two \(t.engine.binaryName) processes on the same session would mix up its history. "
                + "Stop it in the app and continue in Terminal?"
            alert.addButton(withTitle: "Stop and Open in Terminal")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
            s.stop()
        }
        let cwd = t.worktreePath ?? m.project.folder
        let cmd: String
        if t.engine == .codex {
            guard let codex = AppModel.codexPath() else { return }
            cmd = ExternalTools.codexResumeCommand(cwd: cwd, codexPath: codex, sessionId: sid)
        } else {
            cmd = ExternalTools.resumeCommand(cwd: cwd, claudePath: claude, sessionId: sid)
        }
        var err: NSDictionary?
        NSAppleScript(source: ExternalTools.terminalScript(command: cmd))?.executeAndReturnError(&err)
        if let err {
            let alert = NSAlert()
            alert.messageText = "Could not open Terminal"
            alert.informativeText = (err[NSAppleScript.errorMessage] as? String ?? "\(err)")
                + "\n\nAllow ClaudeTeam to control Terminal in System Settings → Privacy & Security → Automation, or run:\n" + cmd
            alert.runModal()
        }
    }

    /// Settings → thread limits and idle stop, applied to the open project.
    func applyThreadSettings() {
        let minutes = Self.intSetting(Self.idleMinutesKey, 30)
        for (pid, rt) in runtimes {
            rt.threads.maxRunning = max(1, ProjectPrefs.maxThreads(pid) ?? Self.intSetting(Self.maxThreadsKey, 3))
            rt.threads.setIdleTimeout(minutes > 0 ? TimeInterval(minutes * 60) : nil)
            rt.handoff.threshold = max(20_000, Self.intSetting(Self.handoffTokensKey, 150_000))
        }
    }

    func setClaudePath(_ path: String) {
        UserDefaults.standard.set(path, forKey: Self.claudePathKey)
        locateClaude()
        reopen()
    }

    /// Re-create the session of the current project (after the claude path changes).
    func reopen() {
        guard let p = project else { return }
        if let rt = runtimes.removeValue(forKey: p.id) {
            rt.session.stop()
            rt.threads.stopAll()
        }
        session = nil
        open(p)
    }

    func chooseClaudeBinary() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.showsHiddenFiles = true
        panel.message = "Choose the claude executable (usually ~/.local/bin/claude)"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        setClaudePath(url.path)
    }

    func showImages(_ paths: [String], at index: Int) {
        guard !paths.isEmpty else { return }
        imageViewer = ImageViewerState(paths: paths, index: min(max(index, 0), paths.count - 1))
    }

    /// Shows or hides the terminal panel; the first show opens a terminal in the current folder.
    func toggleTerminal() {
        guard project != nil else { return }
        showTerminal.toggle()
        if showTerminal, let pid = project?.id, terminals.tabs(projectId: pid).isEmpty { openTerminal() }
    }

    /// Opens a terminal tab. No folder: the open thread's folder (its worktree), else the project folder.
    func openTerminal(folder: String? = nil, title: String? = nil) {
        guard let p = project else { return }
        var dir = folder
        var name = title
        if dir == nil, let id = selectedThreadId, let t = threadManager?.threads.first(where: { $0.id == id }),
           let w = t.worktreePath {
            dir = w
            name = t.title
        }
        let cwd = dir ?? p.folder
        terminals.open(projectId: p.id, cwd: cwd, title: name ?? (cwd as NSString).lastPathComponent)
        showTerminal = true
    }

    func shutdown() {
        terminals.closeAll()
        ekxChats.stop()
        for rt in runtimes.values {
            rt.session.stop()
            rt.threads.stopAll()
        }
        // stop() closes stdin and only signals later; the app is about to exit, so make sure nothing outlives it.
        ProcessRegistry.reapAll(wait: 2)
        server?.stop()
    }

    // MARK: - Quyền

    func decide(_ id: String, _ choice: PermissionChoice) {
        broker.decide(id, choice)
    }

    private func runtime(for threadId: String) -> ProjectRuntime? {
        directory.projectId(of: threadId).flatMap { runtimes[$0] }
    }

    private func show(_ ask: PermissionAsk) {
        guard let rt = runtime(for: ask.threadId) else { return }
        if rt.session.threadId == ask.threadId {
            rt.session.addPermission(ask)
        } else if let s = rt.threads.existingSession(for: ask.threadId) {
            s.addPermission(ask)
            rt.threads.permissionAsked(ask.threadId)
        }
    }

    private func resolve(_ ask: PermissionAsk, _ outcome: PermissionOutcome) {
        guard let rt = runtime(for: ask.threadId) else { return }
        if rt.session.threadId == ask.threadId {
            rt.session.resolvePermission(id: ask.id, outcome: outcome)
        } else if let s = rt.threads.existingSession(for: ask.threadId) {
            s.resolvePermission(id: ask.id, outcome: outcome)
            rt.threads.permissionAnswered(ask.threadId)
        }
    }

    // MARK: - Threads

    fileprivate func handleThreadTool(_ method: String, _ params: JSONValue, _ threadId: String) -> Result<JSONValue, AppSocketError>? {
        guard let rt = runtime(for: threadId) else {
            return [
                "spawn_thread", "list_threads", "read_thread", "message_thread", "close_thread", "report",
                "review_checks", "request_review", "memory_read", "memory_write",
            ].contains(method) || IncidentManager.toolNames.contains(method)
                ? .failure(AppSocketError("This project is not open in the app.")) : nil
        }
        if let r = rt.memory.handle(method: method, params: params) { return r }
        let pid = directory.projectId(of: threadId)
        if let r = rt.incidents.handle(method: method, params: params, caller: threadId, projectId: pid) { return r }
        // A thread started for an incident: the app adds the incident instructions and links the thread to it.
        if method == "spawn_thread", let iid = params["incident_id"]?.stringValue?.trimmingCharacters(in: .whitespaces),
           !iid.isEmpty, var p = params.objectValue,
           let prompt = params["prompt"]?.stringValue, !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            guard rt.incidents.incident(iid) != nil else { return .failure(AppSocketError("unknown incident_id \(iid)")) }
            p["prompt"] = .string(prompt + IncidentPrompts.threadBrief(incidentId: iid,
                                                                       otherCode: ProjectPrefs.allOtherCode(pid ?? rt.incidents.projectId)))
            let r = rt.threads.handle(method: method, params: .object(p), caller: threadId)
            if case .success(let v)? = r, let tid = v["thread_id"]?.stringValue {
                rt.incidents.link(threadId: tid, incidentId: iid)
            }
            return r
        }
        return rt.threads.handle(method: method, params: params, caller: threadId)
    }

    /// `browser`: reads run at once; actions that change the page (click, type, eval) go through the permission card.
    nonisolated static func browserTool(_ params: JSONValue, threadId: String, broker: PermissionBroker) async -> Result<JSONValue, AppSocketError> {
        let action = params["action"]?.stringValue ?? ""
        if ["click", "type", "eval"].contains(action) {
            let verdict = await broker.ask(threadId: threadId, toolName: "browser_\(action)", input: params)
            guard verdict["behavior"]?.stringValue == "allow" else {
                return .failure(AppSocketError(verdict["message"]?.stringValue ?? "The user did not allow this browser action."))
            }
        }
        let store: WebBrowserStore? = await MainActor.run {
            guard let app = AppModel.current else { return nil }
            app.openWeb()
            return app.web
        }
        guard let store else { return .failure(AppSocketError("The ClaudeTeam app is not ready.")) }
        return await store.run(params)
    }

    /// `terminal`: runs commands in the app's terminal panel, so the user sees and can stop them. `run` asks first.
    nonisolated static func terminalTool(_ params: JSONValue, threadId: String, broker: PermissionBroker) async -> Result<JSONValue, AppSocketError> {
        let action = params["action"]?.stringValue ?? ""
        if action == "run" {
            let verdict = await broker.ask(threadId: threadId, toolName: "terminal_run", input: params)
            guard verdict["behavior"]?.stringValue == "allow" else {
                return .failure(AppSocketError(verdict["message"]?.stringValue ?? "The user did not allow this command."))
            }
        }
        let wait = min(max(params["wait_ms"]?.intValue ?? 1500, 0), 15_000)
        let started: Result<JSONValue, AppSocketError>? = await MainActor.run {
            AppModel.current?.terminalStart(params, threadId: threadId)
        }
        guard let started else { return .failure(AppSocketError("The ClaudeTeam app is not ready.")) }
        guard case .success(let v) = started, action == "run", let idx = v["tab"]?.intValue else { return started }
        try? await Task.sleep(nanoseconds: UInt64(wait) * 1_000_000)
        return await MainActor.run {
            guard let app = AppModel.current else { return started }
            return app.terminalRead(project: app.projectIdFor(thread: threadId), tab: idx, lines: params["lines"]?.intValue ?? 40, extra: ["tab": .number(Double(idx))])
        }
    }

    fileprivate func projectIdFor(thread: String) -> String? { directory.projectId(of: thread) }

    fileprivate func terminalRead(project pid: String?, tab: Int, lines: Int, extra: [String: JSONValue] = [:]) -> Result<JSONValue, AppSocketError> {
        guard let pid else { return .failure(AppSocketError("This project is not open in the app.")) }
        let list = terminals.tabs(projectId: pid)
        guard list.indices.contains(tab) else { return .failure(AppSocketError("No terminal tab \(tab); use action list.")) }
        let data = list[tab].view.getTerminal().getBufferAsData()
        let text = String(decoding: data, as: UTF8.self)
        var rows = text.components(separatedBy: "\n").map { $0.replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression) }
        while rows.last?.isEmpty == true { rows.removeLast() }
        var out = extra
        out["output"] = .string(rows.suffix(min(max(lines, 1), 300)).joined(separator: "\n"))
        return .success(.object(out))
    }

    fileprivate func terminalStart(_ params: JSONValue, threadId: String) -> Result<JSONValue, AppSocketError> {
        guard let pid = directory.projectId(of: threadId), let proj = projectList.first(where: { $0.id == pid }) else {
            return .failure(AppSocketError("This project is not open in the app."))
        }
        let list = terminals.tabs(projectId: pid)
        switch params["action"]?.stringValue ?? "" {
        case "list":
            return .success(.array(list.enumerated().map { i, t in ["tab": .number(Double(i)), "title": .string(t.title), "cwd": .string(t.cwd)] }))
        case "read":
            return terminalRead(project: pid, tab: params["tab"]?.intValue ?? max(list.count - 1, 0), lines: params["lines"]?.intValue ?? 60)
        case "close":
            guard let i = params["tab"]?.intValue, list.indices.contains(i) else { return .failure(AppSocketError("close needs a tab index.")) }
            terminals.close(list[i].id)
            return .success("closed")
        case "run":
            guard let cmd = params["command"]?.stringValue, !cmd.isEmpty else { return .failure(AppSocketError("run needs a command.")) }
            var index = params["tab"]?.intValue
            if let i = index, !list.indices.contains(i) { return .failure(AppSocketError("No terminal tab \(i); use action list.")) }
            if index == nil {
                let rt = runtime(for: threadId)
                let cwd = params["cwd"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 }
                    ?? rt?.threads.threads.first(where: { $0.id == threadId })?.worktreePath ?? proj.folder
                terminals.open(projectId: pid, cwd: cwd, title: params["title"]?.stringValue ?? (cwd as NSString).lastPathComponent)
                if project?.id == pid { showTerminal = true }
                index = terminals.tabs(projectId: pid).count - 1
            }
            let all = terminals.tabs(projectId: pid)
            guard let i = index, all.indices.contains(i) else { return .failure(AppSocketError("Could not open a terminal.")) }
            all[i].view.send(txt: cmd + "\n")
            return .success(["tab": .number(Double(i))])
        default:
            return .failure(AppSocketError("unknown action."))
        }
    }

    /// `jira_read` from any session: one read tool of the Jira MCP server, called with the Jira tab's sign-in.
    /// `JiraClient` refuses every tool that is not a read.
    nonisolated static func jiraRead(_ params: JSONValue) async -> Result<JSONValue, AppSocketError> {
        guard let client = await MainActor.run(body: { AppModel.current?.jira.client }) else {
            return .failure(AppSocketError("The ClaudeTeam app is not ready."))
        }
        guard await client.hasToken else {
            return .failure(AppSocketError("Jira is not signed in. Ask the user to sign in from the Jira tab of the ClaudeTeam app."))
        }
        let tool = (params["tool"]?.stringValue ?? "").trimmingCharacters(in: .whitespaces)
        do {
            if tool.isEmpty || tool == "list" { return .success(.string(try await client.readTools().compactString())) }
            var text = try await client.callReadTool(tool, arguments: params["arguments"] ?? .object([:]))
            let cap = 60_000
            if text.count > cap { text = String(text.prefix(cap)) + "\n[cut at \(cap) characters: ask for fewer fields or a smaller limit]" }
            return .success(.string(text))
        } catch {
            return .failure(AppSocketError(error.localizedDescription))
        }
    }

    /// `jira_write`: runs right away, no card (user decision 2026-12-10: cards are too much). `JiraClient`
    /// refuses reads and deletes here.
    nonisolated static func jiraWrite(_ params: JSONValue) async -> Result<JSONValue, AppSocketError> {
        guard let client = await MainActor.run(body: { AppModel.current?.jira.client }) else {
            return .failure(AppSocketError("The ClaudeTeam app is not ready."))
        }
        guard await client.hasToken else {
            return .failure(AppSocketError("Jira is not signed in. Ask the user to sign in from the Jira tab of the ClaudeTeam app."))
        }
        let tool = (params["tool"]?.stringValue ?? "").trimmingCharacters(in: .whitespaces)
        do {
            if tool.isEmpty || tool == "list" { return .success(.string(try await client.writeTools().compactString())) }
            return .success(.string(try await client.callWriteTool(tool, arguments: params["arguments"] ?? .object([:]))))
        } catch {
            return .failure(AppSocketError(error.localizedDescription))
        }
    }

    /// `ekx_read` from any session: one read tool of the EKX MCP server, called with the EKX window's sign-in.
    /// `EKXClient` refuses every tool that is not a read. `show` also runs the search in the window.
    nonisolated static func ekxRead(_ params: JSONValue, threadId: String) async -> Result<JSONValue, AppSocketError> {
        guard let client = await MainActor.run(body: { AppModel.current?.ekx.client }) else {
            return .failure(AppSocketError("The ClaudeTeam app is not ready."))
        }
        guard await client.hasToken else {
            await MainActor.run { AppModel.current?.openEKX() }
            return .failure(AppSocketError("EKX is not signed in. The app now shows its EKX window: ask the user to sign in there, then try again."))
        }
        let tool = (params["tool"]?.stringValue ?? "").trimmingCharacters(in: .whitespaces)
        let args = params["arguments"] ?? .object([:])
        do {
            if tool.isEmpty || tool == "list" { return .success(.string(try await client.readTools().compactString())) }
            if tool == "search_ekx", !ThreadIdentity.isWiki(threadId), params["show"]?.boolValue == true, let q = args["query"]?.stringValue {
                await MainActor.run {
                    AppModel.current?.openEKX()
                    AppModel.current?.ekx.show(query: q, filter: args["fq"]?.stringValue)
                }
            }
            var text = try await client.callReadTool(tool, arguments: args)
            let cap = 60_000
            if text.count > cap { text = String(text.prefix(cap)) + "\n[cut at \(cap) characters: ask for fewer hits or fields]" }
            return .success(.string(text))
        } catch EKXError.notSignedIn {
            await MainActor.run { AppModel.current?.openEKX() }
            return .failure(AppSocketError("The EKX sign-in has expired. The app now shows its EKX window: ask the user to sign in there, then try again."))
        } catch {
            return .failure(AppSocketError(error.localizedDescription))
        }
    }

    func openThread(_ id: String) {
        inspectorTab = .threads
        selectedThreadId = id
        showInspector = true
    }

    private func persistRule(projectId: String, rule: ToolRule) {
        try? permissions?.set(projectId: projectId, toolPattern: rule.pattern, decision: .allow)
        if project?.id == projectId { loadRules(projectId: projectId) }
    }
}

/// One running project.
@MainActor
final class ProjectRuntime {
    let session: ChatSession
    let threads: ThreadManager
    let memory: ProjectMemory
    let handoff: OrchestratorHandoff
    let incidents: IncidentManager

    init(session: ChatSession, threads: ThreadManager, memory: ProjectMemory, handoff: OrchestratorHandoff,
         incidents: IncidentManager) {
        self.session = session
        self.threads = threads
        self.memory = memory
        self.handoff = handoff
        self.incidents = incidents
    }
}
