import Foundation

/// Client dùng trong claudeteam-mcp (đồng bộ, chặn thread gọi).
public struct AppSocketClient: Sendable {
    public let socketPath: String
    public let token: String
    public let threadId: String
    public let timeout: TimeInterval

    public init(socketPath: String, token: String, threadId: String = "", timeout: TimeInterval = 600) {
        self.socketPath = socketPath; self.token = token
        self.threadId = threadId; self.timeout = timeout
    }

    /// Đọc `CLAUDETEAM_SOCK`, `CLAUDETEAM_TOKEN`, `CLAUDETEAM_THREAD_ID`.
    public static func fromEnvironment(_ env: [String: String] = ProcessInfo.processInfo.environment) throws -> AppSocketClient {
        guard let path = env["CLAUDETEAM_SOCK"], !path.isEmpty else {
            throw AppSocketError("CLAUDETEAM_SOCK is not set")
        }
        return AppSocketClient(socketPath: path, token: env["CLAUDETEAM_TOKEN"] ?? "",
                               threadId: env["CLAUDETEAM_THREAD_ID"] ?? "")
    }

    /// Gọi app. Ném `AppSocketError` nếu app trả `ok: false` hoặc kết nối lỗi.
    public func call(_ method: String, params: JSONValue = .object([:])) throws -> JSONValue {
        let fd = try SocketIO.makeSocket()
        defer { close(fd) }
        var addr = try SocketIO.makeAddress(path: socketPath)
        let rc = withUnsafePointer(to: &addr) { p in
            p.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard rc == 0 else { throw AppSocketError("Cannot connect to the app: \(String(cString: strerror(errno)))") }
        SocketIO.setTimeouts(fd: fd, seconds: timeout)

        let req = Request(token: token, method: method, params: params, threadId: threadId)
        var data = try JSONEncoder().encode(req)
        data.append(0x0A)
        try SocketIO.writeAll(fd: fd, data: data)
        guard let line = try SocketIO.readLine(fd: fd) else { throw AppSocketError("The app closed the connection without replying") }
        let resp = try JSONDecoder().decode(Response.self, from: line)
        guard resp.ok else { throw AppSocketError(resp.error ?? "app_error") }
        return resp.result ?? .null
    }
}
