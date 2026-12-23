import Foundation
import Combine

/// Một cuộc chat (orchestrator hoặc thread con) gắn với một `SessionHost`. Chạy trên main actor, UI quan sát trực tiếp.
/// - Phiên mới: tin đầu tiên kèm khối vai trò (`RoleBlock`), mọi tin có dòng `[now …]`.
/// - `session_id` được báo qua `onSessionId` khi lượt đầu xong (để lưu DB và resume).
/// - Resume không còn phiên → tự mở phiên mới (một lần), gửi lại tin vừa rồi và báo trong chat.
/// - Đổi model: dừng process, lượt kế tiếp chạy lại với `--resume` và model mới.
@MainActor
public final class ChatSession: ObservableObject {
    @Published public private(set) var items: [ChatItem] = []
    @Published public private(set) var state: SessionState = .notStarted
    /// Model người dùng chọn (alias hoặc tên đầy đủ); nil = mặc định của claude.
    @Published public private(set) var model: String?
    /// Model thật đang chạy, lấy từ `system/init`.
    @Published public private(set) var runningModel: String?
    @Published public private(set) var usage = TokenUsage()
    @Published public private(set) var lastUsage: TokenUsage?
    /// Context size of the current claude session: input (incl. cache) + output of the last main-chain API call.
    /// nil until the first turn of a session. Used for the handoff threshold (not `lastUsage`, which sums every API
    /// call of a turn).
    @Published public private(set) var contextTokens: Int?
    @Published public private(set) var lastCostUSD: Double?
    /// Cost of this app run's turns (stored totals: `UsageStore`).
    @Published public private(set) var totalCostUSD: Double = 0
    /// The last turn read under half its input from the cache (see `CacheCheck`).
    @Published public private(set) var cacheLow = false
    /// Dòng trạng thái tạm (API đang thử lại…).
    @Published public private(set) var statusNote: String?
    @Published public private(set) var sessionId: String?

    public let threadId: String
    /// CLI of this chat (orchestrators and most threads: claude).
    public let engine: ThreadEngine
    public var onSessionId: ((String?) -> Void)?
    public var onModelChange: ((String?) -> Void)?
    /// Lượt bị ngắt, đổi model hoặc process chết: app huỷ thẻ quyền đang chờ của thread.
    public var onTurnAborted: (() -> Void)?
    /// A turn finished: the `result` event and the assistant text of that turn.
    public var onResult: ((ResultEvent, String) -> Void)?
    /// A turn finished: its cost and tokens, to store.
    public var onUsage: ((UsageSample) -> Void)?
    /// Codex threads: approval requests from codex (claude asks through its permission_prompt MCP tool instead).
    public var approvalHandler: (@Sendable (_ toolName: String, _ input: JSONValue) async -> Bool)?
    /// A message (user, orchestrator or report) was sent down to claude.
    public var onDeliver: (() -> Void)?

    /// Every event of the running process.
    public var onEvent: ((StreamEvent) -> Void)?

    private var log: ChatLog
    private var host: EngineHost?
    /// Engine of the last started process (`SessionConfig.engine`), for messages.
    private var engineName = "claude"
    /// Role block sent with the first message of each process (settable: the orchestrator's role includes project
    /// notes and instructions, refreshed at a handoff).
    public var rolePrompt: String?
    /// The user's message, before it is shown or sent. Return true when handled (shown, not sent): the handoff uses it.
    public var interceptSend: ((String) -> Bool)?
    private var needsRole: Bool
    private var triedFreshAfterResumeFailure = false
    /// Tin cuối đã gửi xuống process mà chưa có `result`, để gửi lại nếu phải mở phiên mới vì resume hỏng.
    private var lastDelivered: String?
    private let makeConfig: (_ model: String?) -> SessionConfig
    /// Thread reports that arrived while busy; sent together after the current turn.
    private var pendingReports: [String] = []
    private var costMeter: CostMeter
    private var turnsThisProcess = 0
    private var lastResultAt: Date?
    /// Context size seen on an assistant message during the current turn.
    private var turnContext: Int?

    public init(threadId: String, sessionId: String?, model: String?, rolePrompt: String?,
                history: [TranscriptEntry] = [], costBaseline: Double = 0, engine: ThreadEngine = .claude,
                makeConfig: @escaping (_ model: String?) -> SessionConfig) {
        self.threadId = threadId
        self.engine = engine
        self.engineName = engine.binaryName
        self.sessionId = sessionId
        self.model = model
        self.rolePrompt = rolePrompt
        // Also on resume: the role may have changed since the session started (new app version), and the
        // newest <claudeteam-role> block wins. Costs one role block per launch.
        self.needsRole = rolePrompt != nil
        self.makeConfig = makeConfig
        self.costMeter = CostMeter(last: costBaseline)
        self.log = ChatLog(history: history)
        self.items = log.items
    }

    public var isBusy: Bool { state == .busy || state == .starting }

    // MARK: - Điều khiển

    /// Chạy process (resume nếu đã có session). Đang chạy thì không làm gì.
    public func start() {
        if let h = host, h.state.isRunning { return }
        var cfg = makeConfig(model)
        if let sid = sessionId {
            cfg.resume = sid
            cfg.sessionId = nil
        } else {
            cfg.resume = nil
            cfg.sessionId = UUID().uuidString.lowercased()
        }
        DiagLog.shared.log("session start \(threadId) resume=\(cfg.resume != nil) model=\(model ?? "default")")
        costMeter.processStarted(resumed: cfg.resume != nil)
        turnsThisProcess = 0
        lastResultAt = nil
        engineName = cfg.engine.binaryName
        let h: EngineHost
        if cfg.engine == .codex {
            let codex = CodexHost(config: cfg)
            codex.approvalHandler = approvalHandler
            h = codex
        } else {
            h = SessionHost(config: cfg)
        }
        let hid = ObjectIdentifier(h)
        h.onEvent = { [weak self] ev in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.handle(ev, host: hid) } }
        }
        h.onStateChange = { [weak self] s in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.handleState(s, host: hid) } }
        }
        host = h
        do {
            try h.start()
        } catch {
            host = nil
            note(.error, "Could not start \(engineName) (\(cfg.executable)): \(error.localizedDescription)")
            DiagLog.shared.log("session could not start \(threadId): \(error.localizedDescription)")
        }
    }

    public func send(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        log.appendUser(trimmed)
        items = log.items
        if interceptSend?(trimmed) == true { return }
        deliver(trimmed)
    }

    /// Sends `text` to claude but shows `display` as the user's bubble (e.g. a question asked from the Jira tab,
    /// sent with the issue's details).
    public func send(_ text: String, display: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        log.appendUser(display)
        items = log.items
        // During a handoff the message waits for the new session, like a typed one.
        if interceptSend?(trimmed) == true { return }
        deliver(trimmed)
    }

    /// Sends text to claude without a user bubble, showing `notice` instead (app requests such as the handoff summary).
    public func sendQuiet(_ text: String, notice: String? = nil) {
        if let notice { note(.info, notice) }
        deliver(text)
    }

    /// Sends text after the current turn ends (or now when idle), without a bubble.
    public func sendAfterTurn(_ text: String) {
        if isBusy || host?.state == .busy { pendingReports.append(text) } else { deliver(text) }
    }

    /// Time of the last user or assistant message (history included).
    public var lastActivity: Date? {
        items.last(where: { $0.kind == .user || $0.kind == .assistant })?.time
    }

    /// Leaves the current claude session: the next message opens a new one (with the role block again).
    public func startFresh() {
        if let h = host {
            host = nil
            h.stop(grace: 2)
        }
        log.finishTurn()
        state = .stopped
        sessionId = nil
        onSessionId?(nil)
        needsRole = rolePrompt != nil
        lastUsage = nil
        contextTokens = nil
        turnContext = nil
        cacheLow = false
        costMeter = CostMeter()
        triedFreshAfterResumeFailure = false
    }

    /// Shows a handoff card and sends the `[handoff]…[/handoff]` message to the (new) session.
    public func deliverHandoff(_ raw: String, display: String) {
        log.appendHandoff(display)
        items = log.items
        deliver(raw)
    }

    /// Sends a `[thread-report …]` (shown as a report card, not a user bubble). Busy → batched until the turn ends.
    public func deliverReport(raw: String, attributes: [String: String], body: String) {
        log.appendReport(body: body, attributes: attributes)
        items = log.items
        if isBusy || host?.state == .busy {
            pendingReports.append(raw)
        } else {
            deliver(raw)
        }
    }

    /// Text of the last assistant message that has text (a message holding only tool calls is skipped).
    public var lastAssistantText: String {
        items.last(where: { $0.kind == .assistant && !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })?.text ?? ""
    }

    /// Bấm Dừng: ngắt lượt, bỏ tin đang xếp hàng, huỷ thẻ quyền đang chờ.
    public func interrupt() {
        guard let h = host, h.state.isRunning else { return }
        _ = try? h.interrupt()
        onTurnAborted?()
    }

    public func stop() {
        host?.stop(grace: 3)
    }

    /// Đổi model. Đang chạy thì dừng process; tin kế tiếp chạy lại `--resume` với model mới.
    public func changeModel(_ newModel: String?) {
        let m = newModel?.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalized = (m?.isEmpty ?? true) ? nil : m
        guard normalized != model else { return }
        model = normalized
        onModelChange?(normalized)
        if let h = host {
            host = nil
            h.stop(grace: 2)
            log.finishTurn()
            state = .stopped
            onTurnAborted?()
        }
        note(.info, "Switched model to \(normalized ?? "\(engineName) default"). The next turn re-reads the history without cache.")
    }

    public func addPermission(_ ask: PermissionAsk) {
        log.addPermission(ask)
        items = log.items
    }

    public func resolvePermission(id: String, outcome: PermissionOutcome) {
        log.resolvePermission(id: id, outcome: outcome)
        items = log.items
    }

    // MARK: - Nội bộ

    /// Gửi xuống process (tự chạy/resume nếu chưa chạy). Thêm khối vai trò cho tin đầu của phiên mới và dòng `[now …]`.
    private func deliver(_ text: String) {
        if host?.state.isRunning != true { start() }
        guard let h = host else { return }
        var payload = text
        let usedRole = needsRole
        if needsRole, let role = rolePrompt {
            payload = RoleBlock.wrap(role, text: payload)
            needsRole = false
        }
        lastDelivered = text
        onDeliver?()
        do {
            try h.send(NowStamp.prefix(payload))
        } catch {
            if usedRole { needsRole = true }
            note(.error, "Could not send the message: \(error)")
        }
    }

    private func handle(_ ev: StreamEvent, host hid: ObjectIdentifier) {
        guard let h = host, ObjectIdentifier(h) == hid else { return }
        onEvent?(ev)
        switch ev {
        case .systemInit(let info):
            runningModel = info.model
            // Save the session id as soon as claude starts (not only after the first turn), so a thread whose
            // first turn never finished (app quit, crash) can still be resumed and its history shown.
            if let sid = info.sessionId, !sid.isEmpty, sid != sessionId {
                sessionId = sid
                onSessionId?(sid)
            }
        case .assistant(let m):
            if m.parentToolUseId == nil, let u = m.usage, u.totalInput > 0 {
                turnContext = u.totalInput + u.outputTokens
            }
        case .apiRetry(let r):
            var s = "API error, retrying \(r.attempt)/\(r.maxRetries)"
            if let code = r.errorStatus { s += " (HTTP \(code))" }
            statusNote = s + "…"
        case .other(let type, _, let raw) where type == "codex.notice":
            statusNote = raw["message"]?.stringValue
        case .result(let r):
            statusNote = nil
            lastDelivered = nil
            let cost = costMeter.turnCost(total: r.totalCostUSD)
            lastCostUSD = cost
            totalCostUSD += cost
            lastUsage = r.tokens
            usage = usage + r.tokens
            if let c = turnContext {
                contextTokens = c
            } else if r.tokens.totalInput > 0 {
                // No per-message usage (old claude): average over the API calls of the turn.
                contextTokens = r.tokens.totalInput / max(1, r.numTurns ?? 1) + r.tokens.outputTokens / max(1, r.numTurns ?? 1)
            }
            turnContext = nil
            turnsThisProcess += 1
            let now = Date()
            cacheLow = CacheCheck.isLow(turnsThisProcess: turnsThisProcess, last: r.tokens,
                                        gap: lastResultAt.map { now.timeIntervalSince($0) })
            lastResultAt = now
            if !r.isSuccess { DiagLog.shared.log("turn error \(threadId): \(r.subtype)") }
            if let sid = r.sessionId ?? h.sessionId, sid != sessionId {
                sessionId = sid
                onSessionId?(sid)
            }
            onUsage?(UsageSample(sessionId: sessionId, costUSD: cost, cumulativeUSD: r.totalCostUSD, tokens: r.tokens))
        default:
            break
        }
        log.apply(ev)
        items = log.items
        if case .result(let r) = ev {
            // The result event carries the turn's final message; the chat log may not hold it yet.
            let finalText = r.isSuccess ? r.text.trimmingCharacters(in: .whitespacesAndNewlines) : ""
            onResult?(r, finalText.isEmpty ? lastAssistantText : r.text)
            if !pendingReports.isEmpty {
                let batch = pendingReports.joined(separator: "\n\n")
                pendingReports.removeAll()
                deliver(batch)
            }
        }
    }

    private func handleState(_ s: SessionState, host hid: ObjectIdentifier) {
        guard let h = host, ObjectIdentifier(h) == hid else { return }
        state = s
        guard case .failed(let f) = s else { return }
        DiagLog.shared.log("session failed \(threadId): \(f)")
        log.finishTurn()
        onTurnAborted?()
        host = nil
        switch f {
        case .resumeNotFound(let sid):
            sessionId = nil
            contextTokens = nil
            onSessionId?(nil)
            needsRole = rolePrompt != nil
            if triedFreshAfterResumeFailure {
                note(.error, "Could not open session \(sid).")
            } else {
                triedFreshAfterResumeFailure = true
                note(.info, "Previous session (\(sid.prefix(8))…) not found, started a new session.")
                if let again = lastDelivered { deliver(again) } else { start() }
            }
        case .exited(let code, let tail):
            let detail = tail.isEmpty ? "" : "\n\(tail)"
            note(.error, "\(engineName) exited (code \(code)). Send another message to restart it.\(detail)")
        case .launch(let msg):
            note(.error, "Could not start \(engineName): \(msg)")
        }
    }

    private func note(_ kind: ChatItem.Kind, _ text: String) {
        log.appendNotice(kind, text)
        items = log.items
    }
}
