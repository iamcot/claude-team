import Foundation

public enum MCPHTTPError: Error, LocalizedError {
    case unauthorized(wwwAuthenticate: String?)
    case http(Int, String)
    case rpc(Int, String)
    case badResponse(String)
    case toolError(String)
    case network(String)

    public var errorDescription: String? {
        switch self {
        case .unauthorized: return "The server asked to sign in again."
        case .http(let c, let s): return "Server answered HTTP \(c). \(s)"
        case .rpc(let c, let s): return "Server error \(c): \(s)"
        case .badResponse(let s): return "Unexpected answer from the server: \(s)"
        case .toolError(let s): return s
        case .network(let s): return "Cannot reach the server (\(s)). Check that you are on the company network or VPN."
        }
    }
}

/// Minimal MCP client over Streamable HTTP (JSON-RPC in POST bodies, answers as JSON or SSE).
/// Only what a read-only list needs: initialize, tools/list, tools/call. No server-initiated requests.
public final class MCPHTTPClient: @unchecked Sendable {
    public let url: URL
    public let session: URLSession
    public static let protocolVersion = "2025-06-18"

    /// What the server tells its clients to know first (`instructions` of `initialize`).
    public private(set) var instructions: String?
    private var sessionId: String?
    private var negotiatedVersion: String?
    private var nextId = 1
    private var initialized = false

    public init(url: URL, session: URLSession = .shared) {
        self.url = url
        self.session = session
    }

    public func reset() {
        sessionId = nil
        negotiatedVersion = nil
        initialized = false
    }

    /// Sends one request; `token` nil sends no Authorization (used to get the 401 + discovery header).
    public func request(_ method: String, params: JSONValue?, token: String?) async throws -> JSONValue {
        if !initialized && method != "initialize" {
            try await initialize(token: token)
        }
        do {
            return try await send(method, params: params, token: token)
        } catch MCPHTTPError.http(404, _) where sessionId != nil && method != "initialize" {
            // Session expired on the server: start a new one once.
            reset()
            try await initialize(token: token)
            return try await send(method, params: params, token: token)
        }
    }

    public func initialize(token: String?) async throws {
        let params: JSONValue = [
            "protocolVersion": .string(Self.protocolVersion),
            "capabilities": [:],
            "clientInfo": ["name": "claudeteam", "title": "ClaudeTeam", "version": .string(ClaudeTeamCore.version)],
        ]
        let result = try await send("initialize", params: params, token: token)
        instructions = result["instructions"]?.stringValue
        negotiatedVersion = result["protocolVersion"]?.stringValue ?? Self.protocolVersion
        initialized = true
        _ = try? await post(["jsonrpc": "2.0", "method": "notifications/initialized"], token: token)
    }

    public func callTool(_ name: String, arguments: JSONValue, token: String?) async throws -> JSONValue {
        let result = try await request("tools/call", params: ["name": .string(name), "arguments": arguments], token: token)
        if result["isError"]?.boolValue == true {
            throw MCPHTTPError.toolError(Self.text(of: result) ?? "The tool \(name) failed.")
        }
        return result
    }

    /// The JSON a tools/call result carries: its text parsed as JSON, else `structuredContent`
    /// (FastMCP servers wrap a string return as `{"result": "<json>"}` there).
    public static func json(of result: JSONValue) -> JSONValue? {
        if let t = text(of: result), let v = JSONValue.parse(t) { return v }
        guard let s = result["structuredContent"], !s.isNull else { return nil }
        if let inner = s["result"]?.stringValue, let v = JSONValue.parse(inner) { return v }
        return s
    }

    /// Joined text items of a tools/call result.
    public static func text(of result: JSONValue) -> String? {
        let parts = (result["content"]?.arrayValue ?? []).compactMap { item -> String? in
            item["type"]?.stringValue == "text" ? item["text"]?.stringValue : nil
        }
        return parts.isEmpty ? nil : parts.joined(separator: "\n")
    }

    private func send(_ method: String, params: JSONValue?, token: String?) async throws -> JSONValue {
        let id = nextId
        nextId += 1
        var msg: [String: JSONValue] = ["jsonrpc": "2.0", "id": .number(Double(id)), "method": .string(method)]
        if let params { msg["params"] = params }
        let (data, resp) = try await post(.object(msg), token: token)
        let type = (resp.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
        let messages: [JSONValue]
        if type.contains("text/event-stream") {
            messages = Self.sseMessages(data)
        } else if let v = JSONValue.parse(data) {
            messages = v.arrayValue ?? [v]
        } else {
            throw MCPHTTPError.badResponse(OAuthClient.snippet(data))
        }
        guard let reply = messages.first(where: { $0["id"]?.intValue == id && ($0["result"] != nil || $0["error"] != nil) }) else {
            throw MCPHTTPError.badResponse("no answer to \(method)")
        }
        if let e = reply["error"] {
            throw MCPHTTPError.rpc(e["code"]?.intValue ?? 0, e["message"]?.stringValue ?? e.compactString())
        }
        return reply["result"] ?? .null
    }

    private func post(_ body: JSONValue, token: String?) async throws -> (Data, HTTPURLResponse) {
        var req = URLRequest(url: url, timeoutInterval: 60)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        if let token { req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        if let sessionId { req.setValue(sessionId, forHTTPHeaderField: "Mcp-Session-Id") }
        if let negotiatedVersion { req.setValue(negotiatedVersion, forHTTPHeaderField: "MCP-Protocol-Version") }
        req.httpBody = try JSONEncoder().encode(body)
        let data: Data
        let resp: URLResponse
        do {
            (data, resp) = try await session.data(for: req)
        } catch let e as URLError {
            throw MCPHTTPError.network(e.localizedDescription)
        }
        guard let http = resp as? HTTPURLResponse else { throw MCPHTTPError.badResponse("not HTTP") }
        if let sid = http.value(forHTTPHeaderField: "Mcp-Session-Id") { sessionId = sid }
        if http.statusCode == 401 {
            throw MCPHTTPError.unauthorized(wwwAuthenticate: http.value(forHTTPHeaderField: "WWW-Authenticate"))
        }
        guard (200..<300).contains(http.statusCode) else {
            throw MCPHTTPError.http(http.statusCode, OAuthClient.snippet(data))
        }
        return (data, http)
    }

    /// JSON messages in the `data:` fields of an SSE body (multi-line data joined with newlines).
    public static func sseMessages(_ data: Data) -> [JSONValue] {
        let text = String(decoding: data, as: UTF8.self).replacingOccurrences(of: "\r\n", with: "\n")
        var out: [JSONValue] = []
        for event in text.components(separatedBy: "\n\n") {
            let lines = event.split(separator: "\n", omittingEmptySubsequences: false)
            let payload = lines.compactMap { line -> String? in
                guard line.hasPrefix("data:") else { return nil }
                var v = line.dropFirst(5)
                if v.first == " " { v = v.dropFirst() }
                return String(v)
            }.joined(separator: "\n")
            if !payload.isEmpty, let v = JSONValue.parse(payload) { out.append(v) }
        }
        return out
    }
}
