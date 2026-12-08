import Foundation

public enum SessionFailure: Equatable, Sendable {
    /// Không chạy được binary.
    case launch(String)
    /// Process thoát bất thường.
    case exited(code: Int32, stderrTail: String)
    /// `--resume` vào session-id không còn: caller nên mở phiên mới (bài học deskbuddy).
    case resumeNotFound(sessionId: String)
}

public enum SessionState: Equatable, Sendable {
    case notStarted
    case starting
    case idle
    case busy
    case stopped
    case failed(SessionFailure)

    public var isRunning: Bool {
        switch self {
        case .starting, .idle, .busy: return true
        default: return false
        }
    }
}

public enum SessionError: Error, Equatable {
    case notRunning
    case alreadyRunning
    case writeFailed(String)
}

/// Bọc một process `claude -p` stream-json giữ sống.
///
/// - Gửi tin khi idle; đang bận thì xếp hàng, gửi tiếp khi có event `result`.
/// - Event và trạng thái được báo qua `onEvent` / `onStateChange` trên một queue nối tiếp riêng,
///   theo đúng thứ tự, không giữ khoá nội bộ (gọi lại `state`, `send` trong callback được).
/// - Đặt `onEvent`/`onStateChange` trước khi `start()`.
public final class SessionHost: @unchecked Sendable {
    public var onEvent: (@Sendable (StreamEvent) -> Void)?
    public var onStateChange: (@Sendable (SessionState) -> Void)?

    private static let ignoreSIGPIPE: Void = { _ = signal(SIGPIPE, SIG_IGN) }()

    private let queue = DispatchQueue(label: "claudeteam.session.host")
    private let callbackQueue = DispatchQueue(label: "claudeteam.session.callback")

    private var config: SessionConfig
    private var process: Process?
    private var stdinHandle: FileHandle?
    private var generation = 0
    private var pending: [String] = []
    private var _state: SessionState = .notStarted
    private var _sessionId: String?
    private var _usage = TokenUsage()
    private var _lastResult: ResultEvent?
    private var _initInfo: SystemInit?
    private var stopRequested = false
    private var launchedWithResume: String?
    private var sawEventThisLaunch = false
    private var exitStatus: Int32?
    private var stdoutClosed = false
    private var stderrTail: [String] = []

    public init(config: SessionConfig) {
        _ = Self.ignoreSIGPIPE
        self.config = config
        self._sessionId = config.resume ?? config.sessionId
    }

    // MARK: - Trạng thái

    public var state: SessionState { queue.sync { _state } }
    public var sessionId: String? { queue.sync { _sessionId } }
    /// Cộng dồn token của mọi lượt từ khi tạo host.
    public var usage: TokenUsage { queue.sync { _usage } }
    public var lastResult: ResultEvent? { queue.sync { _lastResult } }
    public var initInfo: SystemInit? { queue.sync { _initInfo } }
    public var pendingCount: Int { queue.sync { pending.count } }
    public var stderrLines: [String] { queue.sync { stderrTail } }

    // MARK: - Điều khiển

    /// Chạy process. Tin đã xếp hàng (từ lần chạy trước) được gửi tiếp.
    public func start() throws {
        try queue.sync { try _launch(resume: config.resume) }
    }

    /// Chạy lại sau khi dừng hoặc lỗi, resume đúng session hiện tại.
    public func restart() throws {
        try queue.sync {
            guard !_state.isRunning else { throw SessionError.alreadyRunning }
            try _launch(resume: _sessionId ?? config.resume)
        }
    }

    /// Gửi một tin người dùng. Idle thì gửi ngay; đang bận thì gửi ngay nếu `sendWhileBusy`, không thì xếp hàng.
    public func send(_ text: String) throws {
        let line = Self.userMessageLine(text)
        try queue.sync {
            switch _state {
            case .idle:
                try _write(line)
                _setState(.busy)
            case .busy where config.sendWhileBusy:
                // Gửi ngay giữa lượt (như CLI): claude tự chèn tin vào lượt đang chạy.
                try _write(line)
            case .busy, .starting:
                pending.append(line)
            default:
                throw SessionError.notRunning
            }
        }
    }

    /// Ngắt lượt đang chạy (control_request interrupt). Bỏ các tin đang xếp hàng; trả về số tin bị bỏ.
    @discardableResult
    public func interrupt() throws -> Int {
        try queue.sync {
            guard _state.isRunning else { throw SessionError.notRunning }
            let dropped = pending.count
            pending.removeAll()
            let req: JSONValue = [
                "type": "control_request",
                "request_id": .string(UUID().uuidString),
                "request": ["subtype": "interrupt"],
            ]
            try _write(req.compactString())
            return dropped
        }
    }

    /// Dừng: đóng stdin để claude kết thúc gọn; quá `grace` giây thì SIGTERM, thêm 5 giây thì SIGKILL.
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
        DispatchQueue.global().asyncAfter(deadline: .now() + grace) {
            guard target.isRunning else { return }
            target.terminate()
            DispatchQueue.global().asyncAfter(deadline: .now() + 5) {
                if target.isRunning { kill(pid, SIGKILL) }
            }
        }
    }

    /// Dòng stream-json cho một tin người dùng.
    public static func userMessageLine(_ text: String) -> String {
        let msg: JSONValue = ["type": "user", "message": ["role": "user", "content": .string(text)]]
        return msg.compactString()
    }

    // MARK: - Nội bộ (chạy trên `queue`)

    private func _launch(resume: String?) throws {
        guard !_state.isRunning else { throw SessionError.alreadyRunning }
        var cfg = config
        cfg.resume = resume
        if resume != nil { cfg.sessionId = nil }

        generation += 1
        let gen = generation
        stopRequested = false
        launchedWithResume = resume
        sawEventThisLaunch = false
        exitStatus = nil
        stdoutClosed = false
        stderrTail.removeAll()

        let p = Process()
        p.executableURL = URL(fileURLWithPath: cfg.executable)
        p.arguments = cfg.arguments()
        p.currentDirectoryURL = URL(fileURLWithPath: cfg.cwd)
        p.environment = cfg.processEnvironment()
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
        ProcessRegistry.record(pid: p.processIdentifier, tag: cfg.pidTag ?? "")
        stdinHandle = inPipe.fileHandleForWriting
        startReader(outPipe.fileHandleForReading, gen: gen, isStdout: true)
        startReader(errPipe.fileHandleForReading, gen: gen, isStdout: false)
        _setState(.idle)
        _flushPending()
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
            if isStdout {
                self?.queue.async { self?._stdoutClosed(gen) }
            }
        }
        t.name = isStdout ? "claudeteam.session.stdout" : "claudeteam.session.stderr"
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
        guard let ev = StreamEvent.parse(line: line) else { return }
        sawEventThisLaunch = true
        if let sid = ev.sessionId, !sid.isEmpty { _sessionId = sid }
        switch ev {
        case .systemInit(let info):
            _initInfo = info
        case .result(let r):
            _lastResult = r
            _usage = _usage + r.tokens
            // Lượt xong: về idle rồi gửi tin đang xếp hàng (nếu có).
            if _state == .busy { _setState(.idle) }
            _flushPending()
        case .assistant, .streamDelta:
            // Lượt do claude tự mở (ví dụ thông báo task nền) khi đang idle.
            if _state == .idle { _setState(.busy) }
        default:
            break
        }
        let cb = onEvent
        callbackQueue.async { cb?(ev) }
    }

    private func _flushPending() {
        guard _state == .idle, !pending.isEmpty else { return }
        let line = pending.removeFirst()
        do {
            try _write(line)
            _setState(.busy)
        } catch {
            pending.insert(line, at: 0)
        }
    }

    private func _write(_ line: String) throws {
        guard let h = stdinHandle else { throw SessionError.notRunning }
        do {
            try h.write(contentsOf: Data((line + "\n").utf8))
        } catch {
            throw SessionError.writeFailed(error.localizedDescription)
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

    /// Chỉ chốt trạng thái khi process đã thoát VÀ đã đọc hết stdout, để không mất event cuối.
    private func _finishIfDone(_ gen: Int) {
        guard let status = exitStatus, stdoutClosed, _state.isRunning else { return }
        process = nil
        try? stdinHandle?.close()
        stdinHandle = nil
        if stopRequested {
            _setState(.stopped)
            return
        }
        let tail = stderrTail.suffix(5).joined(separator: "\n")
        if let resume = launchedWithResume, status != 0,
           !sawEventThisLaunch || tail.localizedCaseInsensitiveContains("no conversation found") {
            _setState(.failed(.resumeNotFound(sessionId: resume)))
            return
        }
        _setState(.failed(.exited(code: status, stderrTail: tail)))
    }

    private func _setState(_ s: SessionState) {
        guard s != _state else { return }
        _state = s
        let cb = onStateChange
        callbackQueue.async { cb?(s) }
    }
}
