import Foundation

/// Runs a thread on the OpenAI Codex CLI: one `codex exec --json` process per turn (`codex exec … resume <id>` after
/// the first), its JSONL translated into `StreamEvent`s by `CodexTranslator`.
///
/// Same contract as `SessionHost` for `ChatSession`: `start()` makes the host ready (idle) without a process, `send`
/// runs a turn (idle) or queues the message until the turn ends (busy: `codex exec` reads its prompt once, so a message
/// cannot join a running turn), `interrupt` stops the turn (SIGINT), `stop` ends the host.
/// Callbacks come in order on a private serial queue.
public final class CodexHost: EngineHost, @unchecked Sendable {
    public var onEvent: (@Sendable (StreamEvent) -> Void)?
    public var onStateChange: (@Sendable (SessionState) -> Void)?

    private static let ignoreSIGPIPE: Void = { _ = signal(SIGPIPE, SIG_IGN) }()

    private let queue = DispatchQueue(label: "claudeteam.codex.host")
    private let callbackQueue = DispatchQueue(label: "claudeteam.codex.callback")

    private let config: SessionConfig
    private var process: Process?
    private var generation = 0
    private var pending: [String] = []
    private var _state: SessionState = .notStarted
    private var _sessionId: String?
    private var translator: CodexTranslator
    private var launchedWithResume: String?
    private var sawEventThisLaunch = false
    private var interruptRequested = false
    private var stopRequested = false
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

    public func start() throws {
        try queue.sync {
            guard !_state.isRunning else { throw SessionError.alreadyRunning }
            stopRequested = false
            _setState(.idle)
        }
    }

    public func send(_ text: String) throws {
        try queue.sync {
            switch _state {
            case .idle:
                try _launch(prompt: text)
            case .busy, .starting:
                pending.append(text)
            default:
                throw SessionError.notRunning
            }
        }
    }

    /// Stops the running turn. Drops queued messages; returns how many.
    @discardableResult
    public func interrupt() throws -> Int {
        try queue.sync {
            guard _state.isRunning else { throw SessionError.notRunning }
            let dropped = pending.count
            pending.removeAll()
            guard let p = process, p.isRunning else { return dropped }
            interruptRequested = true
            p.interrupt()
            let pid = p.processIdentifier
            DispatchQueue.global().asyncAfter(deadline: .now() + 5) {
                if p.isRunning { p.terminate() }
                DispatchQueue.global().asyncAfter(deadline: .now() + 5) { if p.isRunning { kill(pid, SIGKILL) } }
            }
            return dropped
        }
    }

    public func stop(grace: TimeInterval = 10) {
        let target: Process? = queue.sync {
            stopRequested = true
            pending.removeAll()
            guard let p = process, p.isRunning else {
                if _state.isRunning { _setState(.stopped) }
                return nil
            }
            return p
        }
        guard let target else { return }
        let pid = target.processIdentifier
        target.interrupt()
        DispatchQueue.global().asyncAfter(deadline: .now() + grace) {
            guard target.isRunning else { return }
            target.terminate()
            DispatchQueue.global().asyncAfter(deadline: .now() + 5) { if target.isRunning { kill(pid, SIGKILL) } }
        }
    }

    // MARK: - Internal (on `queue`)

    private func _launch(prompt: String) throws {
        generation += 1
        let gen = generation
        let resume = _sessionId
        launchedWithResume = resume
        sawEventThisLaunch = false
        interruptRequested = false
        exitStatus = nil
        stdoutClosed = false
        stderrTail.removeAll()
        translator = CodexTranslator(cwd: config.cwd, model: config.model, threadId: resume)

        let p = Process()
        p.executableURL = URL(fileURLWithPath: config.executable)
        p.arguments = config.codexArguments(resume: resume)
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
        do {
            try p.run()
        } catch {
            _setState(.failed(.launch(error.localizedDescription)))
            throw error
        }
        process = p
        ProcessRegistry.record(pid: p.processIdentifier, tag: config.pidTag ?? "")
        _setState(.busy)
        startReader(outPipe.fileHandleForReading, gen: gen, isStdout: true)
        startReader(errPipe.fileHandleForReading, gen: gen, isStdout: false)
        // The prompt goes on stdin (`-`); closing it tells codex the prompt is complete.
        let input = inPipe.fileHandleForWriting
        DispatchQueue.global().async {
            try? input.write(contentsOf: Data(prompt.utf8))
            try? input.close()
        }
    }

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
        guard isStdout else {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                stderrTail.append(String(trimmed.prefix(500)))
                if stderrTail.count > 20 { stderrTail.removeFirst(stderrTail.count - 20) }
            }
            return
        }
        let events = translator.translate(line: line)
        guard !events.isEmpty else { return }
        sawEventThisLaunch = true
        for ev in events {
            if case .systemInit(let info) = ev, let sid = info.sessionId, !sid.isEmpty { _sessionId = sid }
            _emit(ev)
        }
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

    /// The turn's process is gone and stdout is drained: end the turn (synthesising a result if codex did not), then
    /// run the next queued message.
    private func _finishIfDone(_ gen: Int) {
        guard let status = exitStatus, stdoutClosed, process != nil else { return }
        process = nil
        let tail = stderrTail.suffix(5).joined(separator: "\n")
        if !translator.turnEnded {
            if let resume = launchedWithResume, status != 0, !sawEventThisLaunch, !interruptRequested, !stopRequested {
                // Unknown or deleted codex session: ChatSession opens a new one and resends the message.
                DiagLog.shared.log("codex resume failed (\(status)): \(tail.prefix(300))")
                _setState(.failed(.resumeNotFound(sessionId: resume)))
                return
            }
            _emit(translator.syntheticEnd(interrupted: interruptRequested || stopRequested, exitCode: status, stderrTail: tail))
        }
        if stopRequested {
            _setState(.stopped)
            return
        }
        _setState(.idle)
        guard !pending.isEmpty else { return }
        // Messages sent during the turn: one new turn with all of them.
        let next = pending.joined(separator: "\n\n")
        pending.removeAll()
        do {
            try _launch(prompt: next)
        } catch {
            DiagLog.shared.log("codex could not start the next turn: \(error.localizedDescription)")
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
