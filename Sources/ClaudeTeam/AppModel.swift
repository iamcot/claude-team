import AppKit
import Foundation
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
    @Published var inspectorTab: InspectorTab = .threads
    @Published private(set) var openFiles: [URL] = []

    let broker: PermissionBroker
    private let router: AppRouter
    private let ruleBook: RuleBook
    private var db: Database?
    private var projects: ProjectStore?
    private var permissions: PermissionStore?
    private var server: AppSocketServer?

    static let claudePathKey = "claudeteam.claudePath"
    static let lastProjectKey = "claudeteam.lastProjectId"

    init() {
        let book = RuleBook()
        ruleBook = book
        broker = PermissionBroker(
            rules: { threadId in
                guard let pid = ThreadIdentity.projectId(ofOrchestrator: threadId) else { return [] }
                return book.rules(projectId: pid)
            },
            saveRule: { threadId, rule in
                guard let pid = ThreadIdentity.projectId(ofOrchestrator: threadId) else { return }
                guard book.add(projectId: pid, rule: rule) else { return }
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { AppModel.current?.persistRule(projectId: pid, rule: rule) }
                }
            },
            policy: { threadId, toolName in ThreadIdentity.rolePolicy(threadId: threadId, toolName: toolName) })
        router = AppRouter(broker: broker)
        AppModel.current = self

        broker.onAsk = { ask in
            DispatchQueue.main.async { MainActor.assumeIsolated { AppModel.current?.show(ask) } }
        }
        broker.onResolved = { ask, outcome in
            DispatchQueue.main.async { MainActor.assumeIsolated { AppModel.current?.resolve(ask, outcome) } }
        }
        bootstrap()
    }

    /// Một app chỉ có một AppModel; callback từ queue khác tìm lại qua đây.
    static weak var current: AppModel?

    // MARK: - Khởi động

    private func bootstrap() {
        do {
            let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claudeteam", isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            let db = try openAppDatabase()
            self.db = db
            projects = ProjectStore(db: db)
            permissions = PermissionStore(db: db)
        } catch {
            setupError = "Could not open ~/.claudeteam/app.db: \(error)"
            return
        }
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
        let p = Project(name: url.lastPathComponent, folder: url.path, model: ModelChoice.defaultAlias)
        do {
            try projects?.insert(p)
            reloadProjects()
        } catch {
            setupError = "Could not save the project: \(error)"
            return
        }
        open(p)
    }

    func reloadProjects() {
        projectList = (try? projects?.list()) ?? []
    }

    func open(_ p: Project) {
        if session != nil && project?.id == p.id { return }
        session?.stop()
        project = p
        openFiles = []
        inspectorTab = .threads
        UserDefaults.standard.set(p.id, forKey: Self.lastProjectKey)
        loadRules(projectId: p.id)

        guard let claude = claudePath else {
            session = nil
            return
        }
        guard let mcp = mcpBinaryPath, let srv = server else {
            setupError = "claudeteam-mcp was not found next to the app executable. Run scripts/run.sh to build both."
            return
        }
        let ctx = LaunchContext(claudePath: claude, mcpBinaryPath: mcp, socketPath: srv.socketPath, token: srv.token)
        let history = p.orchestratorSessionId.map { TranscriptLoader.load(sessionId: $0) } ?? []
        let pid = p.id
        let s = ChatSession(threadId: ThreadIdentity.orchestrator(projectId: pid),
                            sessionId: p.orchestratorSessionId, model: p.model,
                            rolePrompt: Prompts.orchestratorRole, history: history) { model in
            SessionFactory.orchestrator(ctx, project: p, model: model)
        }
        s.onSessionId = { [weak self] sid in
            try? self?.projects?.setOrchestratorSession(id: pid, sessionId: sid)
        }
        s.onModelChange = { [weak self] m in
            try? self?.projects?.setModel(id: pid, model: m)
            if var cur = self?.project, cur.id == pid { cur.model = m; self?.project = cur }
        }
        let broker = self.broker
        let tid = s.threadId
        s.onTurnAborted = { broker.cancelAll(threadId: tid) }
        session = s
    }

    private func loadRules(projectId: String) {
        let list = ((try? permissions?.list(projectId: projectId)) ?? [])
            .filter { $0.decision == .allow }
            .compactMap { ToolRule(pattern: $0.toolPattern) }
        ruleBook.set(projectId: projectId, rules: list)
        rules = list
    }

    func removeRule(_ rule: ToolRule) {
        guard let pid = project?.id else { return }
        try? permissions?.remove(projectId: pid, toolPattern: rule.pattern)
        loadRules(projectId: pid)
    }

    /// Open a file from the explorer in a tab of the right column.
    func openFile(_ url: URL) {
        if !openFiles.contains(url) { openFiles.append(url) }
        inspectorTab = .file(url)
        showInspector = true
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
        guard let p = project, let url = URL(string: "vscode://file" + p.folder) else { return }
        NSWorkspace.shared.open(url)
    }

    func setClaudePath(_ path: String) {
        UserDefaults.standard.set(path, forKey: Self.claudePathKey)
        locateClaude()
        reopen()
    }

    /// Re-create the session of the current project (after the claude path changes).
    func reopen() {
        guard let p = project else { return }
        session?.stop()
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

    func shutdown() {
        session?.stop()
        server?.stop()
    }

    // MARK: - Quyền

    func decide(_ id: String, _ choice: PermissionChoice) {
        broker.decide(id, choice)
    }

    private func show(_ ask: PermissionAsk) {
        guard let s = session, s.threadId == ask.threadId else { return }
        s.addPermission(ask)
    }

    private func resolve(_ ask: PermissionAsk, _ outcome: PermissionOutcome) {
        guard let s = session, s.threadId == ask.threadId else { return }
        s.resolvePermission(id: ask.id, outcome: outcome)
    }

    private func persistRule(projectId: String, rule: ToolRule) {
        try? permissions?.set(projectId: projectId, toolPattern: rule.pattern, decision: .allow)
        if project?.id == projectId { loadRules(projectId: projectId) }
    }
}
