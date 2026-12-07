import Foundation

/// Giao thức app <-> claudeteam-mcp: mỗi kết nối một dòng JSON yêu cầu, một dòng JSON trả lời.
/// Giữ đúng giao thức của spike/claudeteam_mcp.py.
public struct Request: Codable, Equatable, Sendable {
    public var id: String
    public var token: String
    public var method: String
    public var params: JSONValue
    public var threadId: String

    public init(id: String = UUID().uuidString, token: String, method: String,
                params: JSONValue = .object([:]), threadId: String = "") {
        self.id = id; self.token = token; self.method = method
        self.params = params; self.threadId = threadId
    }

    enum CodingKeys: String, CodingKey {
        case id, token, method, params
        case threadId = "thread_id"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? ""
        token = try c.decodeIfPresent(String.self, forKey: .token) ?? ""
        method = try c.decode(String.self, forKey: .method)
        params = try c.decodeIfPresent(JSONValue.self, forKey: .params) ?? .object([:])
        threadId = try c.decodeIfPresent(String.self, forKey: .threadId) ?? ""
    }
}

public struct Response: Codable, Equatable, Sendable {
    public var id: String
    public var ok: Bool
    public var result: JSONValue?
    public var error: String?

    public init(id: String, ok: Bool, result: JSONValue? = nil, error: String? = nil) {
        self.id = id; self.ok = ok; self.result = result; self.error = error
    }
}

public struct AppSocketError: Error, LocalizedError, Equatable, Sendable {
    public var message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

/// App quyết định trả lời: `(method, params, threadId) async -> Result`.
public typealias AppDispatcher = @Sendable (_ method: String, _ params: JSONValue, _ threadId: String) async
    -> Result<JSONValue, AppSocketError>

/// Đường dẫn mặc định `~/.claudeteam/run`.
public enum AppSocketPaths {
    public static var defaultRunDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".claudeteam", isDirectory: true)
            .appendingPathComponent("run", isDirectory: true)
    }
}
