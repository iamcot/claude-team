import Foundation

/// MCP server stdio (JSON-RPC 2.0, từng dòng). Không giữ dữ liệu: mọi lời gọi chuyển sang app qua socket.
public final class MCPServer {
    private let client: AppSocketClient?
    private let clientError: String?
    private var cachedTools: [JSONValue]?

    public init(client: AppSocketClient) {
        self.client = client; self.clientError = nil
    }

    /// Dùng khi thiếu biến môi trường: server vẫn chạy, tool trả lỗi cho model đọc.
    public init(clientError: String) {
        self.client = nil; self.clientError = clientError
    }

    /// Xử lý một dòng JSON-RPC. Trả dòng trả lời (không có `\n`), hoặc nil nếu là notification / dòng hỏng.
    public func handle(line: String) -> String? {
        guard let msg = JSONValue.parse(line), msg.objectValue != nil else { return nil }
        guard let id = msg["id"] else { return nil }  // notification
        let method = msg["method"]?.stringValue ?? ""
        let params = msg["params"] ?? .object([:])
        var out: [String: JSONValue] = ["jsonrpc": "2.0", "id": id]
        if let result = dispatch(method: method, params: params) {
            out["result"] = result
        } else {
            out["error"] = ["code": -32601, "message": .string("method not found: \(method)")]
        }
        return JSONValue.object(out).compactString()
    }

    /// Vòng đọc stdin (readLine) → ghi stdout, tới khi stdin đóng.
    public func run(output: FileHandle = .standardOutput) {
        while let line = readLine(strippingNewline: true) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { continue }
            if let reply = handle(line: trimmed) {
                output.write(Data((reply + "\n").utf8))
            }
        }
    }

    private func dispatch(method: String, params: JSONValue) -> JSONValue? {
        switch method {
        case "initialize":
            _ = loadTools(force: true)
            return [
                "protocolVersion": .string(params["protocolVersion"]?.stringValue ?? "2025-06-18"),
                "capabilities": ["tools": [:]],
                "serverInfo": ["name": "claudeteam", "version": .string(ClaudeTeamCore.version)],
            ]
        case "ping":
            return [:]
        case "tools/list":
            return ["tools": .array(loadTools(force: false))]
        case "tools/call":
            return callTool(name: params["name"]?.stringValue ?? "", arguments: params["arguments"] ?? .object([:]))
        default:
            return nil
        }
    }

    /// Hỏi app danh sách tool (method `tools.list`). Lỗi hoặc app không trả lời → rỗng.
    private func loadTools(force: Bool) -> [JSONValue] {
        if !force, let cachedTools { return cachedTools }
        var tools: [JSONValue] = []
        if let client, let result = try? client.call("tools.list") {
            tools = result.arrayValue ?? result["tools"]?.arrayValue ?? []
            cachedTools = tools
        }
        return tools
    }

    private func callTool(name: String, arguments: JSONValue) -> JSONValue {
        guard let client else {
            return Self.textResult("error: \(clientError ?? "chưa cấu hình")", isError: true)
        }
        do {
            let result = try client.call(name, params: arguments)
            // permission_prompt: Claude Code đọc chuỗi JSON {"behavior": "allow"|"deny", ...}
            let text = result.stringValue.flatMap { name == "permission_prompt" ? nil : $0 } ?? result.compactString()
            return Self.textResult(text, isError: false)
        } catch {
            return Self.textResult("error: \(error.localizedDescription)", isError: true)
        }
    }

    private static func textResult(_ text: String, isError: Bool) -> JSONValue {
        var r: [String: JSONValue] = ["content": [["type": "text", "text": .string(text)]]]
        if isError { r["isError"] = true }
        return .object(r)
    }
}
