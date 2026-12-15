import Foundation
import Combine

/// Child threads of one project: spawn (worktree + own `claude` process), queue, reports back to the orchestrator,
/// and the orchestrator's thread tools (list/read/message/close) plus the child's `report`.
@MainActor
public final class ThreadManager: ObservableObject {
    @Published public private(set) var threads: [ChatThread] = []

    public let project: Project
    /// Most threads running at once; raising it starts queued threads.
    public var maxRunning = 3 { didSet { if maxRunning > oldValue { schedule() } } }
    /// Stop a thread's process after this long without a turn (nil or 0 = never). Its session is kept:
    /// the next message resumes it with `--resume`.
    public var idleTimeout: TimeInterval? = 30 * 60
    /// Threads that were working when the app last quit and can be resumed (they have a claude session).
    public private(set) var interruptedIds: [String] = []
    /// A thread changed status (app: notifications).
    public var onStatusChange: ((ChatThread) -> Void)?
    /// Report for the orchestrator: raw message, header attributes, body.
    public var onReport: ((_ raw: String, _ attributes: [String: String], _ body: String) -> Void)?
    /// A session was created for a thread (app wires permission cancelling).
    public var onSessionCreated: ((ChatSession) -> Void)?
    /// A thread was spawned (app: open it when the user is not looking at another thread).
    public var onSpawn: ((ChatThread) -> Void)?
    /// Last stored running cost of a claude session (continues its cost meter after an app restart).
    public var costBaseline: (String) -> Double = { _ in 0 }
    /// Engine of a thread when spawn_thread gives none (project setting).
    public var defaultEngine: () -> ThreadEngine = { .claude }
    /// Codex CLI found on this Mac (spawn_thread(engine: codex) fails otherwise).
    public var codexAvailable: () -> Bool = { false }

    private let store: ThreadStore
    private let directory: ThreadDirectory
    private let makeConfig: (_ thread: ChatThread, _ model: String?) -> SessionConfig
    private var sessions: [String: ChatSession] = [:]
    /// First task of a queued thread, sent when it starts.
    private var pendingPrompts: [String: String] = [:]
    /// Threads whose first turn (the task) has not finished yet.
    private var awaitingFirstTurn: Set<String> = []
    /// Threads already nudged once after an announcement-only first turn.
    private var nudged: Set<String> = []
    private var idleTasks: [String: Task<Void, Never>] = [:]
    /// Status of the last `report` call of each thread during its current turn: the turn's final message is then
    /// not reported again (it is usually just "Reported to the orchestrator."), and a blocked thread stays needs_you.
    private var reportedThisTurn: [String: String] = [:]
    /// Threads whose current turn was started by the orchestrator (task, message_thread, retry): only those turns are
    /// reported back. A turn the user started by typing in the thread is answered there, not reported.
    private var orchestratorTurn: Set<String> = []

    /// Sent by Retry (failed thread, or one interrupted when the app quit).
    public static let retryMessage = """
    [from app] Your previous turn did not finish (it failed or the app quit). Check what is already done, \
    continue the task where you left off and finish it in this turn, then end with your report.
    """

    /// Sent to a work thread whose first turn ended with only a short message and no tool call
    /// (e.g. "OK, let me write it now!"): that turn did not do the task, so it is not reported.
    public static let continueNudge = """
    [from app] Your turn ended without doing the task: you used no tools and only announced what you would do. \
    There is no next turn unless you act now. Do the whole task in this turn, then end with your report.
    """
    /// Longest first-turn message that still counts as an announcement (longer text may be the actual work).
    public static let announcementLimit = 600

    public static let reportLimit = 1500

    public init(project: Project, store: ThreadStore, directory: ThreadDirectory,
                makeConfig: @escaping (_ thread: ChatThread, _ model: String?) -> SessionConfig) {
        self.project = project
        self.store = store
        self.directory = directory
        self.makeConfig = makeConfig
        var loaded = (try? store.list(projectId: project.id)) ?? []
        // Threads that were working when the app quit: their process is gone.
        var interrupted: [String] = []
        for i in loaded.indices where [ThreadStatus.running, .queued, .needsYou].contains(loaded[i].status) {
            loaded[i].status = .failed
            if loaded[i].sessionId != nil {
                loaded[i].lastSummary = "Interrupted when the app quit. Retry to resume it."
                interrupted.append(loaded[i].id)
            } else {
                // Queued, never started: its task was only in memory (chat content is not kept in the DB).
                loaded[i].lastSummary = "The app quit before this thread started. Ask the orchestrator to start it again."
            }
            try? store.setStatus(id: loaded[i].id, status: .failed)
            try? store.setLastSummary(id: loaded[i].id, summary: loaded[i].lastSummary)
        }
        threads = loaded
        interruptedIds = interrupted
        for t in loaded { directory.register(threadId: t.id, projectId: project.id, mode: t.mode) }
    }

    public func thread(_ id: String) -> ChatThread? { threads.first { $0.id == id } }

    public var needsYouCount: Int { threads.filter { $0.status == .needsYou }.count }

    /// Session of a thread, created on demand (resumes its claude session on the next message).
    public func session(for id: String) -> ChatSession? {
        if let s = sessions[id] { return s }
        guard let t = thread(id) else { return nil }
        return makeSession(t)
    }

    /// Existing session only (no creation).
    public func existingSession(for id: String) -> ChatSession? { sessions[id] }

    // MARK: - Tools

    /// Handles a thread tool call. nil = not a thread tool.
    public func handle(method: String, params: JSONValue, caller: String) -> Result<JSONValue, AppSocketError>? {
        switch method {
        case "spawn_thread": return spawn(params)
        case "list_threads": return .success(list(status: params["status"]?.stringValue))
        case "read_thread": return read(params)
        case "message_thread": return message(params)
        case "close_thread": return close(params)
        case "report": return report(from: caller, params)
        default: return nil
        }
    }

    public func spawn(_ params: JSONValue) -> Result<JSONValue, AppSocketError> {
        guard let title = params["title"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty,
              let prompt = params["prompt"]?.stringValue, !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return .failure(AppSocketError("title and prompt are required")) }
        // "work" (tool name) and legacy "code" both mean a thread that may change files.
        let mode: ThreadMode = params["mode"]?.stringValue == "research" ? .research : .code
        let askedEngine = params["engine"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 }
        if let askedEngine, ThreadEngine.parse(askedEngine) == nil {
            return .failure(AppSocketError("unknown engine \(askedEngine): use claude or codex"))
        }
        let engine = ThreadEngine.parse(askedEngine) ?? defaultEngine()
        if engine == .codex && !codexAvailable() {
            return .failure(AppSocketError("The Codex CLI (codex) was not found on this Mac. Install it or set its path in Settings, or use engine claude."))
        }
        let askedModel = params["model"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 }
        // The project model is a Claude model: a Codex thread without a model uses the Codex default.
        let model = engine == .codex ? askedModel : (askedModel ?? project.model)
        let id = UUID().uuidString.lowercased()
        let slug = Git.slug(title) + "-" + String(id.prefix(6))

        var t = ChatThread(id: id, projectId: project.id, title: title, mode: mode, status: .queued, model: model,
                           engine: engine)
        switch mode {
        case .code:
            // Default: the thread works directly in the project folder, on the branch checked out there (simplest for
            // the user: no merge, no extra folder). `isolated` (parallel or risky work) gives it its own worktree.
            // Not a git repository (documents, data…): always the project folder.
            guard let repo = Git.topLevel(project.folder) else { break }
            guard params["isolated"]?.boolValue == true else {
                t.baseBranch = WorktreeOps.baseBranch(repo: repo)
                break
            }
            let path = (repo as NSString).appendingPathComponent(".claude-team/worktrees/\(slug)")
            let branch = "claude-team/\(slug)"
            Git.ensureExcluded(repo: repo, pattern: ".claude-team/")
            // Default: the branch checked out in the project folder (main for a new feature branch, or a feature
            // branch whose task results are merged back into it).
            let asked = params["base_branch"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 }
            let current = WorktreeOps.baseBranch(repo: repo)
            let r = Git.addWorktree(repo: repo, path: path, branch: branch, base: asked ?? current ?? "HEAD")
            guard r.ok else { return .failure(AppSocketError("git worktree add failed: \(r.err)")) }
            t.worktreePath = path
            t.branch = branch
            t.baseBranch = asked ?? current
        case .research:
            break
        }
        do { try store.insert(t) } catch { return .failure(AppSocketError("Could not save the thread: \(error)")) }
        _ = try? store.appendEvent(threadId: id, kind: .spawn,
                               payloadJSON: (["mode": .string(mode.rawValue), "model": model.map(JSONValue.string) ?? .null,
                                              "engine": .string(engine.rawValue)] as JSONValue).compactString())
        directory.register(threadId: id, projectId: project.id, mode: mode)
        threads.append(t)
        pendingPrompts[id] = prompt
        schedule()
        let now = thread(id) ?? t
        onSpawn?(now)
        return .success(summary(now))
    }

    public func list(status: String?) -> JSONValue {
        let filtered = threads.filter { status == nil || $0.status.rawValue == status }
        return .array(filtered.map(summary))
    }

    public func read(_ params: JSONValue) -> Result<JSONValue, AppSocketError> {
        guard let id = params["thread_id"]?.stringValue, let t = thread(id) else { return .failure(AppSocketError("unknown thread_id")) }
        let n = max(1, params["last_n"]?.intValue ?? 1)
        var texts: [String] = []
        if let s = sessions[id] {
            texts = s.items.filter { $0.kind == .assistant && !$0.text.isEmpty }.suffix(n).map(\.text)
        } else if let sid = t.sessionId {
            texts = CodexTranscriptLoader.history(engine: t.engine, sessionId: sid).filter { $0.role == .assistant && !$0.text.isEmpty }.suffix(n).map(\.text)
        }
        var out = summary(t).objectValue ?? [:]
        out["messages"] = .array(texts.map { .string(Self.truncate($0, 4000)) })
        return .success(.object(out))
    }

    public func message(_ params: JSONValue) -> Result<JSONValue, AppSocketError> {
        guard let id = params["thread_id"]?.stringValue, let t = thread(id) else { return .failure(AppSocketError("unknown thread_id")) }
        guard let text = params["text"]?.stringValue, !text.isEmpty else { return .failure(AppSocketError("text is required")) }
        if t.status == .needsYou {
            return .failure(AppSocketError("The thread is waiting for the user to answer a permission request; try again later."))
        }
        let msg = "[from orchestrator]\n" + text
        if t.status == .queued, let first = pendingPrompts[id] {
            pendingPrompts[id] = first + "\n\n" + msg
            return .success(["status": "queued", "note": "Added to the task; the thread has not started yet."])
        }
        guard let s = session(for: id) else { return .failure(AppSocketError("no session")) }
        orchestratorTurn.insert(id)
        s.send(msg)
        return .success(["status": .string(thread(id)?.status.rawValue ?? "running")])
    }

    public func close(_ params: JSONValue) -> Result<JSONValue, AppSocketError> {
        guard let id = params["thread_id"]?.stringValue, thread(id) != nil else { return .failure(AppSocketError("unknown thread_id")) }
        markDone(id, note: params["note"]?.stringValue)
        return .success(["status": "done"])
    }

    /// `report` from a child thread: forwarded to the orchestrator now.
    public func report(from caller: String, _ params: JSONValue) -> Result<JSONValue, AppSocketError> {
        guard let t = thread(caller) else { return .failure(AppSocketError("unknown thread")) }
        let text = params["summary"]?.stringValue ?? ""
        let status = params["status"]?.stringValue ?? "progress"
        // Summary before status: the status change fires the notification, which shows lastSummary.
        if !text.isEmpty { setSummary(caller, Self.truncate(text.replacingOccurrences(of: "\n", with: " "), 200)) }
        switch status {
        case "blocked", "needs_decision": setStatus(caller, .needsYou)
        case "done": setStatus(caller, .reviewReady)
        default: break
        }
        reportedThisTurn[caller] = status
        sendReport(t, status: status, body: text)
        return .success(["delivered": true])
    }

    // MARK: - Lifecycle

    /// User marks the thread done in the UI, or the orchestrator calls close_thread.
    public func markDone(_ id: String, note: String? = nil) {
        idleTasks.removeValue(forKey: id)?.cancel()
        sessions[id]?.stop()
        if let note, !note.isEmpty { setSummary(id, note) }
        setStatus(id, .done)
        schedule()
    }

    /// After its worktree was removed (thread done): forget the path, keep the branch.
    public func worktreeRemoved(_ id: String) {
        guard let t = thread(id) else { return }
        try? store.setWorktree(id: id, path: nil, branch: t.branch)
        update(id) { $0.worktreePath = nil }
    }

    /// After its branch was merged and deleted: forget worktree and branch.
    public func branchDeleted(_ id: String) {
        try? store.setWorktree(id: id, path: nil, branch: nil)
        update(id) { $0.worktreePath = nil; $0.branch = nil }
    }

    /// A request from the app (not the user, not the orchestrator), e.g. resolve merge conflicts. Reopens a done
    /// thread; the result is reported to the orchestrator like a normal turn.
    @discardableResult
    public func sendFromApp(_ id: String, _ text: String) -> Bool {
        guard let t = thread(id), t.status != .needsYou else { return false }
        if t.status == .done { setStatus(id, .reviewReady) }
        guard let s = session(for: id) else { return false }
        orchestratorTurn.insert(id)
        s.send("[from app]\n" + text)
        return true
    }

    /// Resume a failed or interrupted thread: send it `retryMessage` (resumes its claude session).
    @discardableResult
    public func retry(_ id: String) -> Bool {
        guard let t = thread(id), t.status == .failed, t.sessionId != nil || sessions[id] != nil,
              let s = session(for: id) else { return false }
        interruptedIds.removeAll { $0 == id }
        if runningCount >= maxRunning {
            pendingPrompts[id] = Self.retryMessage
            setStatus(id, .queued)
            return true
        }
        orchestratorTurn.insert(id)
        s.send(Self.retryMessage)
        return true
    }

    /// Setting "resume interrupted threads at launch".
    public func resumeInterrupted() {
        for id in interruptedIds { retry(id) }
    }

    public func reopen(_ id: String) {
        guard thread(id)?.status == .done else { return }
        setStatus(id, .reviewReady)
    }

    /// A permission card appeared / was answered in the thread.
    public func permissionAsked(_ id: String) { if thread(id) != nil { setStatus(id, .needsYou) } }
    public func permissionAnswered(_ id: String) {
        guard let t = thread(id), t.status == .needsYou else { return }
        setStatus(id, (sessions[id]?.isBusy ?? false) ? .running : .reviewReady)
    }

    public func stopAll() {
        for task in idleTasks.values { task.cancel() }
        idleTasks.removeAll()
        for s in sessions.values { s.stop() }
    }

    /// Apply a new idle timeout: re-arm the timer of every idle thread process.
    public func setIdleTimeout(_ t: TimeInterval?) {
        idleTimeout = t
        for (id, s) in sessions where !s.isBusy && s.state.isRunning { armIdleStop(id) }
    }

    private func armIdleStop(_ id: String) {
        idleTasks[id]?.cancel()
        idleTasks[id] = nil
        guard let timeout = idleTimeout, timeout > 0 else { return }
        idleTasks[id] = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
            guard !Task.isCancelled, let self else { return }
            self.idleTasks[id] = nil
            guard let s = self.sessions[id], !s.isBusy, self.thread(id)?.status != .needsYou else { return }
            s.stop()
        }
    }

    private var runningCount: Int { threads.filter { $0.status == .running || $0.status == .needsYou }.count }

    private func schedule() {
        while runningCount < maxRunning,
              let next = threads.first(where: { $0.status == .queued && pendingPrompts[$0.id] != nil }) {
            let prompt = pendingPrompts.removeValue(forKey: next.id) ?? ""
            guard let s = session(for: next.id) else { break }
            setStatus(next.id, .running)
            if next.sessionId == nil { awaitingFirstTurn.insert(next.id) }
            orchestratorTurn.insert(next.id)
            s.send(prompt)
        }
    }

    private func makeSession(_ t: ChatThread) -> ChatSession {
        let id = t.id
        let cwd = t.worktreePath ?? project.folder
        let folderBranch = t.worktreePath == nil && t.mode == .code && Git.topLevel(project.folder) != nil
            ? (WorktreeOps.baseBranch(repo: project.folder) ?? "HEAD") : nil
        let role = Prompts.threadRole(mode: t.mode, title: t.title, branch: t.worktreePath == nil ? nil : t.branch,
                                      cwd: cwd, folderBranch: folderBranch, engine: t.engine)
        let history = t.sessionId.map { CodexTranscriptLoader.history(engine: t.engine, sessionId: $0) } ?? []
        let snapshot = t
        let s = ChatSession(threadId: id, sessionId: t.sessionId, model: t.model, rolePrompt: role, history: history,
                            costBaseline: t.sessionId.map(costBaseline) ?? 0, engine: t.engine) { [weak self] model in
            let current = self?.thread(id) ?? snapshot
            return self?.makeConfig(current, model) ?? SessionConfig(executable: "/usr/bin/false", cwd: cwd)
        }
        s.onSessionId = { [weak self] sid in
            try? self?.store.setSession(id: id, sessionId: sid)
            self?.update(id) { $0.sessionId = sid }
        }
        s.onModelChange = { [weak self] m in
            try? self?.store.setModel(id: id, model: m)
            self?.update(id) { $0.model = m }
        }
        s.onDeliver = { [weak self] in
            guard let self else { return }
            self.idleTasks[id]?.cancel()
            self.idleTasks[id] = nil
            guard let t = self.thread(id), t.status != .needsYou, t.status != .running else { return }
            // A message to a finished/failed thread starts it again (counts as running, not queued).
            self.setStatus(id, .running)
        }
        s.onResult = { [weak self] r, text in self?.turnFinished(id, r, text) }
        sessions[id] = s
        onSessionCreated?(s)
        return s
    }

    private func turnFinished(_ id: String, _ r: ResultEvent, _ text: String) {
        guard let t = thread(id) else { return }
        if t.status == .done { return }
        let ok = r.isSuccess
        let firstTurn = awaitingFirstTurn.remove(id) != nil
        if ok, let reported = reportedThisTurn.removeValue(forKey: id) {
            orchestratorTurn.remove(id)
            // Already reported during this turn: do not send the closing message as a second report, but show it
            // as the summary (the notification and thread list show the last message, not the earlier report).
            let closing = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !closing.isEmpty { setSummary(id, Self.truncate(closing.replacingOccurrences(of: "\n", with: " "), 200)) }
            if !["blocked", "needs_decision"].contains(reported) { setStatus(id, .reviewReady) }
            armIdleStop(id)
            schedule()
            return
        }
        reportedThisTurn[id] = nil
        guard orchestratorTurn.remove(id) != nil || !ok else {
            // The user talked to the thread directly: update its status and summary, but do not report it.
            setSummary(id, Self.truncate(text.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\n", with: " "), 200))
            setStatus(id, .reviewReady)
            armIdleStop(id)
            schedule()
            return
        }
        if ok, firstTurn, shouldNudge(t, text: text) {
            nudged.insert(id)
            orchestratorTurn.insert(id)
            sessions[id]?.send(Self.continueNudge)
            return
        }
        let body = ok ? text : (r.text.isEmpty ? "Turn ended with an error: \(r.subtype)" : r.text)
        setSummary(id, Self.truncate(body.replacingOccurrences(of: "\n", with: " "), 200))
        setStatus(id, ok ? .reviewReady : .failed)
        sendReport(thread(id) ?? t, status: ok ? "review_ready" : "failed", body: body)
        armIdleStop(id)
        schedule()
    }

    /// First turn of a work thread that used no tool and wrote only a short message: an announcement, not the work.
    private func shouldNudge(_ t: ChatThread, text: String) -> Bool {
        guard t.mode == .code, !nudged.contains(t.id), t.status == .running else { return false }
        let tools = sessions[t.id]?.items.last(where: { $0.kind == .assistant })?.toolCalls.count ?? 0
        return tools == 0 && text.trimmingCharacters(in: .whitespacesAndNewlines).count < Self.announcementLimit
    }

    private func sendReport(_ t: ChatThread, status: String, body: String) {
        let title = t.title.replacingOccurrences(of: "\"", with: "'")
        let header = "[thread-report id=\(t.id) title=\"\(title)\" status=\(status)]"
        let trimmed = Self.truncate(body.trimmingCharacters(in: .whitespacesAndNewlines), Self.reportLimit)
        _ = try? store.appendEvent(threadId: t.id, kind: .report, payloadJSON: (["status": .string(status)] as JSONValue).compactString())
        onReport?(header + "\n" + trimmed, ["id": t.id, "title": t.title, "status": status], trimmed)
    }

    private func setStatus(_ id: String, _ s: ThreadStatus) {
        guard let t = thread(id), t.status != s else { return }
        DiagLog.shared.log("thread \(id) \(t.status.rawValue) -> \(s.rawValue)")
        try? store.setStatus(id: id, status: s)
        _ = try? store.appendEvent(threadId: id, kind: .statusChange, payloadJSON: (["status": .string(s.rawValue)] as JSONValue).compactString())
        update(id) {
            $0.status = s
            $0.resolvedAt = s == .done ? Date() : nil
            $0.updatedAt = Date()
        }
        if let changed = thread(id) { onStatusChange?(changed) }
    }

    private func setSummary(_ id: String, _ text: String) {
        try? store.setLastSummary(id: id, summary: text)
        update(id) { $0.lastSummary = text }
    }

    private func update(_ id: String, _ change: (inout ChatThread) -> Void) {
        guard let i = threads.firstIndex(where: { $0.id == id }) else { return }
        change(&threads[i])
    }

    private func summary(_ t: ChatThread) -> JSONValue {
        var o: [String: JSONValue] = [
            "thread_id": .string(t.id), "title": .string(t.title), "mode": .string(t.mode == .code ? "work" : "research"),
            "status": .string(t.status.rawValue),
        ]
        if let b = t.branch { o["branch"] = .string(b) }
        if let w = t.worktreePath { o["worktree"] = .string(w) }
        if let m = t.model { o["model"] = .string(m) }
        o["engine"] = .string(t.engine.rawValue)
        if let s = t.lastSummary { o["last_summary"] = .string(s) }
        return .object(o)
    }

    static func truncate(_ s: String, _ n: Int) -> String {
        s.count > n ? String(s.prefix(n)) + "…" : s
    }
}
