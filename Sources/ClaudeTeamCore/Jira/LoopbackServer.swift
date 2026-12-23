import Foundation

/// One-shot HTTP listener on 127.0.0.1 for the OAuth redirect (RFC 8252 loopback redirect).
/// Answers `GET <path>?…` (`/callback` unless told otherwise) with a short page and returns the query; other paths get 404 (favicon…).
public final class LoopbackServer: @unchecked Sendable {
    public let port: UInt16
    private let path: String
    /// Name on the page the browser shows at the end ("Signed in to Jira").
    private let service: String
    private var fd: Int32
    private let lock = NSLock()
    private var cancelled = false

    /// `port` 0 picks a free port.
    public init(port: UInt16, path: String = "/callback", service: String = "Jira") throws {
        self.path = path
        self.service = service
        let s = socket(AF_INET, SOCK_STREAM, 0)
        guard s >= 0 else { throw OAuthError.loopback("socket() failed (\(errno))") }
        var yes: Int32 = 1
        setsockopt(s, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(s, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard bound == 0, listen(s, 4) == 0 else {
            let e = errno
            Darwin.close(s)
            throw OAuthError.loopback("port \(port) is busy (\(e))")
        }
        var out = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &out) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(s, $0, &len) }
        }
        fd = s
        self.port = UInt16(bigEndian: out.sin_port)
    }

    deinit { stop() }

    public func stop() {
        lock.lock(); defer { lock.unlock() }
        cancelled = true
        if fd >= 0 { Darwin.close(fd); fd = -1 }
    }

    private var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }

    /// Waits for the browser to hit `path`. Throws `.cancelled` after `stop()`, `.timedOut` after `timeout`.
    public func waitForCallback(timeout: TimeInterval = 300) async throws -> [String: String] {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<[String: String], Error>) in
                DispatchQueue.global(qos: .userInitiated).async {
                    cont.resume(with: Result { try self.acceptLoop(deadline: Date().addingTimeInterval(timeout)) })
                }
            }
        } onCancel: {
            self.stop()
        }
    }

    private func acceptLoop(deadline: Date) throws -> [String: String] {
        while true {
            if isCancelled { throw OAuthError.cancelled }
            if Date() > deadline { throw OAuthError.timedOut }
            lock.lock(); let s = fd; lock.unlock()
            guard s >= 0 else { throw OAuthError.cancelled }
            var p = pollfd(fd: s, events: Int16(POLLIN), revents: 0)
            let r = poll(&p, 1, 250)
            if r <= 0 { continue }
            let c = accept(s, nil, nil)
            if c < 0 { continue }
            defer { Darwin.close(c) }
            var tv = timeval(tv_sec: 5, tv_usec: 0)
            setsockopt(c, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
            var buf = [UInt8](repeating: 0, count: 8192)
            var data = Data()
            while data.count < 65536 {
                let n = recv(c, &buf, buf.count, 0)
                if n <= 0 { break }
                data.append(buf, count: n)
                if data.range(of: Data("\r\n\r\n".utf8)) != nil { break }
            }
            let head = String(decoding: data, as: UTF8.self)
            let firstLine = head.split(separator: "\r\n", maxSplits: 1).first.map(String.init) ?? ""
            let parts = firstLine.split(separator: " ")
            guard parts.count >= 2, parts[0] == "GET",
                  let comps = URLComponents(string: "http://127.0.0.1" + parts[1]),
                  comps.path == path else {
                respond(c, status: "404 Not Found", body: "Not found")
                continue
            }
            var query: [String: String] = [:]
            for item in comps.queryItems ?? [] { query[item.name] = item.value ?? "" }
            let ok = query["error"] == nil
            respond(c, status: "200 OK", body: ok
                ? "<h2>Signed in to \(service)</h2><p>You can close this tab and go back to ClaudeTeam.</p>"
                : "<h2>Sign-in was not completed</h2><p>Go back to ClaudeTeam and try again.</p>")
            return query
        }
    }

    private func respond(_ c: Int32, status: String, body: String) {
        let html = "<!doctype html><html><head><meta charset=\"utf-8\"><title>ClaudeTeam</title></head>"
            + "<body style=\"font-family:-apple-system,sans-serif;padding:40px\">\(body)</body></html>"
        let bytes = Array(html.utf8)
        let resp = "HTTP/1.1 \(status)\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(bytes.count)\r\nConnection: close\r\n\r\n"
        let all = Array(resp.utf8) + bytes
        _ = all.withUnsafeBytes { send(c, $0.baseAddress, all.count, 0) }
    }
}
