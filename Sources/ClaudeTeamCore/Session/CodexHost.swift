import Foundation

/// Runs a thread on the OpenAI Codex CLI through `codex app-server`: one long-lived process per thread, JSON-RPC
/// (JSONL, no "jsonrpc" field) on stdin/stdout. Same contract as `SessionHost` for `ChatSession`:
///
/// - `start()`: launch, `initialize` + `initialized`, then `thread/start` (new) or `thread/resume` (known id). Messages
///   sent before the thread is ready wait and go out as the first turn.
/// - `send`: idle → `turn/start`; busy → `turn/steer` into the running turn (like typing while claude works), or queued
///   for the next turn if the server refuses the steer.
/// - `interrupt`: `turn/interrupt`. `stop`: closes stdin, then SIGTERM/SIGKILL.
/// - Approval requests (`item/commandExecution/requestApproval`, `item/fileChange/requestApproval`) go to
///   `approvalHandler` (the app's `PermissionBroker`); other server requests are refused.
/// - Notifications become `StreamEvent`s (`CodexTranslator`). Callbacks come in order on a private serial queue.
public final class CodexHost: EngineHost, @unchecked Sendable {
    public var onEvent: (@Sendable (StreamEvent) -> Void)?
    public var onStateChange: (@Sendable (SessionState) -> Void)?
    /// Asks the user (or the app's rules) whether a tool may run: tool name and input in claude's terms
    /// (`Bash` + command, `Edit`/`Write` + file_path). nil = decline every request.
    public var approvalHandler: (@Sendable (_ toolName: String, _ input: JSONValue) async -> Bool)?

    private static let ignoreSIGPIPE: Void = { _ = signal(SIGPIPE, SIG_IGN) }()

    private let queue = DispatchQueue(label: "claudeteam.codex.host")
    private let callbackQueue = DispatchQueue(label: "claudeteam.codex.callback")

    private let config: SessionConfig
    private var process: Process?
    private var stdinHandle: FileHandle?
    private var generation = 0
    private var pending: [String] = []
    private var _state: SessionState = .notStarted
    private var _sessionId: String?
    private var translator: CodexTranslator
    private var threadReady = false
    private var nextId = 1
    private var calls: [Int: (_ result: JSONValue?, _ error: String?) -> Void] = [:]
    private var interruptWhenTurnKnown = false
    private var stopRequested = false
    private var resumeFailed = false
    private var exitStatus: Int32?
    private var stdoutClosed = false
    private var stderrTail: [String] = []

    public init(config: SessionConfig) {
        _ = Self.ignoreSIGPIPE
        self.config = config
        // `config.sessionId` is claude's pre-set UUID for a new session; codex picks its own thread id.
        self._sessionId = config.resume
        self.translator = CodexTranslator(cwd: config.cwd, model: config.model, threadId: config.resume)
    }

    public var state: SessionState { queue.sync { _state } }
    public var sessionId: String? { queue.sync { _sessionId } }
    public var pendingCount: Int { queue.sync { pending.count } }

    // MARK: - Control

    public func start() throws {
        try queue.sync { try _launch() }
    }

    public func send(_ text: String) throws {
        try queue.sync {
            switch _state {
            case .idle where threadReady:
                _startTurn(text)
            case .busy where translator.turnId != nil:
                _steer(text)
            case .starting, .idle, .busy:
                pending.append(text)
            default:
                throw SessionError.notRunning
            }
        }
    }

    @discardableResult
    public func interrupt() throws -> Int {
        try queue.sync {
            guard _state.isRunning else { throw SessionError.notRunning }
            let dropped = pending.count
            pending.removeAll()
            guard _state == .busy else { return dropped }
            if let turn = translator.turnId, let tid = _sessionId {
                _call("turn/interrupt", ["threadId": .string(tid), "turnId": .string(turn)]) { _, _ in }
            } else {
                interruptWhenTurnKnown = true
            }
            return dropped
        }
    }

    public func stop(grace: TimeInterval = 10) {
        let target: Process? = queue.sync {
            guard let p = process, p.isRunning else { return nil }
            stopRequested = true
            pending.removeAll()
            try? stdinHandle?.close()
            stdinHandle = nil
            return p
        }
        guard let target else { return }
        let pid = target.processIdentifier
        DispatchQueue.global().asyncAfter(deadline: .now() + min(grace, 3)) {
            guard target.isRunning else { return }
            target.terminate()
            DispatchQueue.global().asyncAfter(deadline: .now() + 5) { if target.isRunning { kill(pid, SIGKILL) } }
        }
    }

    // MARK: - Process (on `queue`)

    private func _launch() throws {
        guard !_state.isRunning else { throw SessionError.alreadyRunning }
        generation += 1
        let gen = generation
        stopRequested = false
        resumeFailed = false
        threadReady = false
        interruptWhenTurnKnown = false
        exitStatus = nil
        stdoutClosed = false
        stderrTail.removeAll()
        calls.removeAll()
        translator = CodexTranslator(cwd: config.cwd, model: config.model, threadId: _sessionId)

        let p = Process()
        p.executableURL = URL(fileURLWithPath: config.executable)
        p.arguments = config.codexAppServerArguments()
        p.currentDirectoryURL = URL(fileURLWithPath: config.cwd)
        p.environment = config.processEnvironment()
        let inPipe = Pipe(), outPipe = Pipe(), errPipe = Pipe()
        p.standardInput = inPipe
        p.standardOutput = outPipe
        p.standardError = errPipe
        p.terminationHandler = { [weak self] proc in
            let status = proc.terminationStatus
            ProcessRegistry.remove(pid: proc.processIdentifier)
            self?.queue.async { self?._processExited(gen, status) }
        }
        _setState(.starting)
        do {
            try p.run()
        } catch {
            _setState(.failed(.launch(error.localizedDescription)))
            throw error
        }
        process = p
        ProcessRegistry.record(pid: p.processIdentifier, tag: config.pidTag ?? "")
        stdinHandle = inPipe.fileHandleForWriting
        startReader(outPipe.fileHandleForReading, gen: gen, isStdout: true)
        startReader(errPipe.fileHandleForReading, gen: gen, isStdout: false)
        _handshake()
    }

    private func _handshake() {
        let info: JSONValue = ["name": "claudeteam", "title": "ClaudeTeam", "version": .string(ClaudeTeamCore.version)]
        _call("initialize", ["clientInfo": info]) { [weak self] _, error in
            guard let self else { return }
            if let error {
                self._fatal("Codex app-server did not start: \(error)")
                return
            }
            self._notify("initialized", [:])
            self._openThread()
        }
    }

    private func _openThread() {
        var params: [String: JSONValue] = [
            "cwd": .string(config.cwd),
            "approvalPolicy": .string(config.codexApprovalPolicy),
            "sandbox": .string(config.codexSandbox),
        ]
        if let m = config.model { params["model"] = .string(m) }
        if let d = config.codexDeveloperInstructions { params["developerInstructions"] = .string(d) }
        let resume = _sessionId
        let method: String
        if let resume {
            method = "thread/resume"
            params["threadId"] = .string(resume)
            params["excludeTurns"] = true
        } else {
            method = "thread/start"
        }
        _call(method, .object(params)) { [weak self] result, error in
            guard let self else { return }
            guard let result, error == nil else {
                if let resume {
                    // Unknown or deleted codex thread: ChatSession opens a new one and resends the message.
                    DiagLog.shared.log("codex thread/resume failed: \(error ?? "")")
                    self.resumeFailed = true
                    self._setState(.failed(.resumeNotFound(sessionId: resume)))
                    self._closeStdin()
                } else {
                    self._fatal("Codex could not start a thread: \(error ?? "no answer")")
                }
                return
            }
            let ev = self.translator.threadReady(result)
            if let sid = self.translator.threadId { self._sessionId = sid }
            self.threadReady = true
            self._emit(ev)
            self._setState(.idle)
            self._flushPending()
        }
    }

    private func _startTurn(_ text: String) {
        guard let tid = _sessionId else { pending.append(text); return }
        translator.turnRequested()
        _setState(.busy)
        var params: [String: JSONValue] = ["threadId": .string(tid), "input": Self.input(text)]
        if let m = config.model { params["model"] = .string(m) }
        _call("turn/start", .object(params)) { [weak self] result, error in
            guard let self else { return }
            if let error {
                self._emit(self.translator.failedTurn("Codex refused the turn: \(error)"))
                self._setState(.idle)
                self._flushPending()
                return
            }
            self.translator.setTurnId(result?["turn"]?["id"]?.stringValue)
            self._turnKnown()
        }
    }

    /// A message typed while the turn runs joins it; if the server refuses (the turn just ended…), it waits for the next.
    private func _steer(_ text: String) {
        guard let tid = _sessionId, let turn = translator.turnId else { pending.append(text); return }
        _call("turn/steer", ["threadId": .string(tid), "input": Self.input(text), "expectedTurnId": .string(turn)]) { [weak self] _, error in
            guard let self, error != nil else { return }
            if self._state == .idle && self.threadReady { self._startTurn(text) } else { self.pending.append(text) }
        }
    }

    private func _turnKnown() {
        guard interruptWhenTurnKnown, let turn = translator.turnId, let tid = _sessionId else { return }
        interruptWhenTurnKnown = false
        _call("turn/interrupt", ["threadId": .string(tid), "turnId": .string(turn)]) { _, _ in }
    }

    private func _flushPending() {
        guard _state == .idle, threadReady, !pending.isEmpty else { return }
        let next = pending.joined(separator: "\n\n")
        pending.removeAll()
        _startTurn(next)
    }

    private static func input(_ text: String) -> JSONValue {
        [["type": "text", "text": .string(text)]]
    }

    // MARK: - JSON-RPC (on `queue`)

    private func _call(_ method: String, _ params: JSONValue, _ done: @escaping (_ result: JSONValue?, _ error: String?) -> Void) {
        let id = nextId
        nextId += 1
        calls[id] = done
        if !_write(["id": .number(Double(id)), "method": .string(method), "params": params]) {
            calls[id] = nil
            done(nil, "codex is not running")
        }
    }

    private func _notify(_ method: String, _ params: JSONValue) {
        _ = _write(["method": .string(method), "params": params])
    }

    @discardableResult
    private func _write(_ msg: JSONValue) -> Bool {
        guard let h = stdinHandle else { return false }
        do {
            try h.write(contentsOf: Data((msg.compactString() + "\n").utf8))
            return true
        } catch {
            return false
        }
    }

    private func _handleMessage(_ msg: JSONValue) {
        let method = msg["method"]?.stringValue
        let id = msg["id"]
        switch (method, id) {
        case (let m?, let rid?):
            _serverRequest(m, id: rid, params: msg["params"] ?? .object([:]))
        case (let m?, nil):
            let params = msg["params"] ?? .object([:])
            let wasTurn = translator.turnId
            let events = translator.notification(method: m, params: params)
            if m == "turn/started", wasTurn == nil { _turnKnown() }
            for ev in events {
                _emit(ev)
                if case .result = ev {
                    if _state == .busy { _setState(.idle) }
                    _flushPending()
                }
            }
        case (nil, let rid?):
            guard let n = rid.intValue, let done = calls.removeValue(forKey: n) else { return }
            if let err = msg["error"], !err.isNull {
                done(nil, err["message"]?.stringValue ?? err.compactString())
            } else {
                done(msg["result"] ?? .object([:]), nil)
            }
        default:
            break
        }
    }

    private func _serverRequest(_ method: String, id: JSONValue, params: JSONValue) {
        guard let req = translator.approvalTool(method: method, params: params) else {
            DiagLog.shared.log("codex request not supported: \(method)")
            _write(["id": id, "error": ["code": -32601, "message": .string("ClaudeTeam does not support \(method)")]])
            return
        }
        let handler = approvalHandler
        Task { [weak self] in
            let ok = await handler?(req.name, req.input) ?? false
            self?.queue.async {
                self?._write(["id": id, "result": ["decision": .string(ok ? "accept" : "decline")]])
            }
        }
    }

    // MARK: - Output and exit (on `queue`)

    private func startReader(_ handle: FileHandle, gen: Int, isStdout: Bool) {
        let t = Thread { [weak self] in
            var buffer = Data()
            while true {
                let chunk = handle.availableData
                if chunk.isEmpty { break }
                buffer.append(chunk)
                while let nl = buffer.firstIndex(of: 0x0A) {
                    let lineData = buffer.subdata(in: buffer.startIndex..<nl)
                    buffer.removeSubrange(buffer.startIndex...nl)
                    let line = String(decoding: lineData, as: UTF8.self)
                    self?.queue.async { self?._handleLine(gen, line, isStdout: isStdout) }
                }
            }
            if !buffer.isEmpty {
                let line = String(decoding: buffer, as: UTF8.self)
                self?.queue.async { self?._handleLine(gen, line, isStdout: isStdout) }
            }
            if isStdout { self?.queue.async { self?._stdoutClosed(gen) } }
        }
        t.name = isStdout ? "claudeteam.codex.stdout" : "claudeteam.codex.stderr"
        t.start()
    }

    private func _handleLine(_ gen: Int, _ line: String, isStdout: Bool) {
        guard gen == generation else { return }
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isStdout else {
            if !trimmed.isEmpty {
                stderrTail.append(String(trimmed.prefix(500)))
                if stderrTail.count > 20 { stderrTail.removeFirst(stderrTail.count - 20) }
            }
            return
        }
        guard !trimmed.isEmpty, let msg = JSONValue.parse(trimmed), msg.objectValue != nil else { return }
        _handleMessage(msg)
    }

    private func _processExited(_ gen: Int, _ status: Int32) {
        guard gen == generation else { return }
        exitStatus = status
        _finishIfDone(gen)
    }

    private func _stdoutClosed(_ gen: Int) {
        guard gen == generation else { return }
        stdoutClosed = true
        _finishIfDone(gen)
    }

    private func _finishIfDone(_ gen: Int) {
        guard let status = exitStatus, stdoutClosed, process != nil else { return }
        process = nil
        try? stdinHandle?.close()
        stdinHandle = nil
        pending.removeAll()
        let stillBusy = _state == .busy
        for done in calls.values { done(nil, "codex exited") }
        calls.removeAll()
        if resumeFailed { return }  // state already failed(.resumeNotFound)
        if stopRequested {
            _setState(.stopped)
            return
        }
        let tail = stderrTail.suffix(5).joined(separator: "\n")
        if stillBusy && _state == .busy {
            _emit(translator.failedTurn("codex exited (code \(status)) during the turn." + (tail.isEmpty ? "" : "\n" + tail)))
        }
        guard _state.isRunning else { return }
        _setState(.failed(.exited(code: status, stderrTail: tail)))
    }

    /// Startup failed: show why and end the process.
    private func _fatal(_ message: String) {
        DiagLog.shared.log(message)
        stderrTail.append(message)
        _closeStdin()
    }

    private func _closeStdin() {
        try? stdinHandle?.close()
        stdinHandle = nil
        if let p = process {
            let pid = p.processIdentifier
            DispatchQueue.global().asyncAfter(deadline: .now() + 3) {
                if p.isRunning { p.terminate() }
                DispatchQueue.global().asyncAfter(deadline: .now() + 5) { if p.isRunning { kill(pid, SIGKILL) } }
            }
        }
    }

    private func _emit(_ ev: StreamEvent) {
        let cb = onEvent
        callbackQueue.async { cb?(ev) }
    }

    private func _setState(_ s: SessionState) {
        guard s != _state else { return }
        _state = s
        let cb = onStateChange
        callbackQueue.async { cb?(s) }
    }
}
