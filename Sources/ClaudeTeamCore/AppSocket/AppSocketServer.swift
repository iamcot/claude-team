import Foundation

/// Server Unix socket trong app. Thư mục run 0700, socket 0600, token ngẫu nhiên ghi ra file 0600.
/// Mỗi kết nối: đọc một dòng yêu cầu → dispatcher → ghi một dòng trả lời → đóng.
public final class AppSocketServer: @unchecked Sendable {
    public let runDirectory: URL
    public private(set) var token: String = ""
    public var socketPath: String { runDirectory.appendingPathComponent("app.sock").path }
    public var tokenPath: String { runDirectory.appendingPathComponent("token").path }

    private let dispatcher: AppDispatcher
    private let lock = NSLock()
    private var listenFD: Int32 = -1
    private var running = false
    private var generation = 0

    public init(runDirectory: URL = AppSocketPaths.defaultRunDirectory, dispatcher: @escaping AppDispatcher) {
        self.runDirectory = runDirectory
        self.dispatcher = dispatcher
    }

    deinit { stop() }

    public func start() throws {
        lock.lock(); defer { lock.unlock() }
        guard !running else { return }
        let fm = FileManager.default
        try fm.createDirectory(at: runDirectory, withIntermediateDirectories: true,
                               attributes: [.posixPermissions: 0o700])
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: runDirectory.path)

        token = Self.randomToken()
        try? fm.removeItem(atPath: tokenPath)
        guard fm.createFile(atPath: tokenPath, contents: Data(token.utf8), attributes: [.posixPermissions: 0o600]) else {
            throw AppSocketError("Could not write the token file")
        }
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: tokenPath)

        unlink(socketPath)  // xoá socket cũ còn sót
        var addr = try SocketIO.makeAddress(path: socketPath)
        let fd = try SocketIO.makeSocket()
        let bindResult = withUnsafePointer(to: &addr) { p in
            p.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bindResult == 0 else {
            let msg = String(cString: strerror(errno)); close(fd)
            throw AppSocketError("bind() failed: \(msg)")
        }
        chmod(socketPath, 0o600)
        guard listen(fd, 16) == 0 else {
            let msg = String(cString: strerror(errno)); close(fd)
            throw AppSocketError("listen() failed: \(msg)")
        }
        listenFD = fd
        running = true
        generation += 1
        let gen = generation
        Thread.detachNewThread { [weak self] in self?.acceptLoop(fd: fd, generation: gen) }
    }

    public func stop() {
        lock.lock()
        let wasRunning = running
        running = false
        lock.unlock()
        guard wasRunning else { return }
        // acceptLoop thấy running = false sau tối đa 200 ms rồi tự đóng fd.
        unlink(socketPath)
        try? FileManager.default.removeItem(atPath: tokenPath)
    }

    private func isRunning(_ gen: Int) -> Bool { lock.lock(); defer { lock.unlock() }; return running && generation == gen }

    private func acceptLoop(fd: Int32, generation gen: Int) {
        defer { close(fd) }
        while isRunning(gen) {
            var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let r = poll(&pfd, 1, 200)
            if r < 0 { if errno == EINTR { continue }; return }
            if r == 0 { continue }
            let conn = accept(fd, nil, nil)
            if conn < 0 { if errno == EINTR || errno == ECONNABORTED { continue }; return }
            #if canImport(Darwin)
            var one: Int32 = 1
            setsockopt(conn, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
            #endif
            Thread.detachNewThread { [weak self] in self?.handle(conn) }
        }
    }

    private func handle(_ conn: Int32) {
        defer { close(conn) }
        let response: Response
        do {
            guard let line = try SocketIO.readLine(fd: conn) else { return }
            if let req = try? JSONDecoder().decode(Request.self, from: line) {
                response = respond(to: req)
            } else {
                response = Response(id: "", ok: false, error: "bad_request")
            }
        } catch {
            return
        }
        guard var out = try? JSONEncoder().encode(response) else { return }
        out.append(0x0A)
        try? SocketIO.writeAll(fd: conn, data: out)
    }

    private func respond(to req: Request) -> Response {
        guard Self.constantTimeEqual(req.token, token) else {
            return Response(id: req.id, ok: false, error: "bad_token")
        }
        let box = ResultBox()
        let sem = DispatchSemaphore(value: 0)
        let dispatcher = self.dispatcher
        Task {
            box.value = await dispatcher(req.method, req.params, req.threadId)
            sem.signal()
        }
        sem.wait()
        switch box.value {
        case .success(let v): return Response(id: req.id, ok: true, result: v)
        case .failure(let e): return Response(id: req.id, ok: false, error: e.message)
        case nil: return Response(id: req.id, ok: false, error: "no_result")
        }
    }

    private final class ResultBox: @unchecked Sendable {
        var value: Result<JSONValue, AppSocketError>?
    }

    private static func randomToken() -> String {
        var g = SystemRandomNumberGenerator()
        return (0..<32).map { _ in String(format: "%02x", UInt8.random(in: 0...255, using: &g)) }.joined()
    }

    private static func constantTimeEqual(_ a: String, _ b: String) -> Bool {
        let x = Array(a.utf8), y = Array(b.utf8)
        guard x.count == y.count, !y.isEmpty else { return false }
        var diff: UInt8 = 0
        for i in 0..<x.count { diff |= x[i] ^ y[i] }
        return diff == 0
    }
}
