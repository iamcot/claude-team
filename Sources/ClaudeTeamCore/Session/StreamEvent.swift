import Foundation

/// Một khối nội dung trong message assistant/user của stream-json.
public enum ContentBlock: Equatable, Sendable {
    case text(String)
    case thinking(String)
    case toolUse(id: String, name: String, input: JSONValue)
    case toolResult(toolUseId: String, content: String, isError: Bool)
    case other(type: String)

    static func parse(_ v: JSONValue) -> ContentBlock {
        let type = v["type"]?.stringValue ?? ""
        switch type {
        case "text":
            return .text(v["text"]?.stringValue ?? "")
        case "thinking":
            return .thinking(v["thinking"]?.stringValue ?? "")
        case "tool_use":
            return .toolUse(id: v["id"]?.stringValue ?? "",
                            name: v["name"]?.stringValue ?? "",
                            input: v["input"] ?? .object([:]))
        case "tool_result":
            return .toolResult(toolUseId: v["tool_use_id"]?.stringValue ?? "",
                               content: ContentBlock.flattenText(v["content"]),
                               isError: v["is_error"]?.boolValue ?? false)
        default:
            return .other(type: type)
        }
    }

    /// `content` của tool_result có thể là chuỗi hoặc mảng khối text.
    static func flattenText(_ v: JSONValue?) -> String {
        guard let v else { return "" }
        if let s = v.stringValue { return s }
        if let arr = v.arrayValue {
            return arr.compactMap { $0["text"]?.stringValue }.joined(separator: "\n")
        }
        return ""
    }
}

/// Message assistant hoặc user (kể cả tool_result) trong stream.
public struct MessageEvent: Equatable, Sendable {
    public var id: String?
    public var model: String?
    public var content: [ContentBlock]
    /// nil = cuộc chat chính; khác nil = message của subagent.
    public var parentToolUseId: String?
    public var sessionId: String?
    /// `message.usage` của một lần gọi API (chỉ message assistant). Khác `result.usage` (cộng mọi lần gọi trong lượt),
    /// đây là kích thước context thật ở lần gọi đó.
    public var usage: TokenUsage? = nil

    /// Ghép mọi khối text.
    public var text: String {
        content.compactMap { if case .text(let t) = $0 { return t } else { return nil } }.joined()
    }
}

public struct SystemInit: Equatable, Sendable {
    public var sessionId: String?
    public var model: String?
    public var cwd: String?
    public var tools: [String]
    public var mcpServers: [MCPServerStatus]
    public var capabilities: [String]
    public var permissionMode: String?
    public var claudeCodeVersion: String?
}

public struct MCPServerStatus: Equatable, Sendable {
    public var name: String
    public var status: String
}

public struct ResultEvent: Equatable, Sendable {
    public var subtype: String
    /// Lưu ý: có thể `subtype == "success"` mà `isError == true` (ví dụ lỗi đăng nhập).
    public var isError: Bool
    public var text: String
    public var totalCostUSD: Double?
    public var sessionId: String?
    public var durationMs: Int?
    public var numTurns: Int?
    public var usage: JSONValue?

    /// Token và cache của cả lượt: cộng mọi lần gọi API trong lượt (mỗi tool call là một lần gọi), nên lớn hơn nhiều
    /// so với context thật khi lượt có nhiều tool call. Kích thước context: `ChatSession.contextTokens`.
    public var tokens: TokenUsage { TokenUsage(usage) }

    /// Lượt thành công thật sự.
    public var isSuccess: Bool { subtype == "success" && !isError }
}

/// Token của một lượt, đọc từ `usage` của event `result`.
public struct TokenUsage: Equatable, Sendable {
    public var inputTokens: Int
    public var outputTokens: Int
    public var cacheReadInputTokens: Int
    public var cacheCreationInputTokens: Int
    public var cacheCreation1h: Int
    public var cacheCreation5m: Int

    public init(inputTokens: Int = 0, outputTokens: Int = 0, cacheReadInputTokens: Int = 0,
                cacheCreationInputTokens: Int = 0, cacheCreation1h: Int = 0, cacheCreation5m: Int = 0) {
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
        self.cacheReadInputTokens = cacheReadInputTokens
        self.cacheCreationInputTokens = cacheCreationInputTokens
        self.cacheCreation1h = cacheCreation1h
        self.cacheCreation5m = cacheCreation5m
    }

    public init(_ usage: JSONValue?) {
        self.init(inputTokens: usage?["input_tokens"]?.intValue ?? 0,
                  outputTokens: usage?["output_tokens"]?.intValue ?? 0,
                  cacheReadInputTokens: usage?["cache_read_input_tokens"]?.intValue ?? 0,
                  cacheCreationInputTokens: usage?["cache_creation_input_tokens"]?.intValue ?? 0,
                  cacheCreation1h: usage?["cache_creation"]?["ephemeral_1h_input_tokens"]?.intValue ?? 0,
                  cacheCreation5m: usage?["cache_creation"]?["ephemeral_5m_input_tokens"]?.intValue ?? 0)
    }

    /// Tổng token đầu vào (thường + đọc cache + ghi cache).
    public var totalInput: Int { inputTokens + cacheReadInputTokens + cacheCreationInputTokens }

    /// Tỉ lệ đầu vào đọc từ cache, 0…1. nil khi chưa có token nào.
    public var cacheHitRatio: Double? {
        totalInput > 0 ? Double(cacheReadInputTokens) / Double(totalInput) : nil
    }

    public static func + (a: TokenUsage, b: TokenUsage) -> TokenUsage {
        TokenUsage(inputTokens: a.inputTokens + b.inputTokens,
                   outputTokens: a.outputTokens + b.outputTokens,
                   cacheReadInputTokens: a.cacheReadInputTokens + b.cacheReadInputTokens,
                   cacheCreationInputTokens: a.cacheCreationInputTokens + b.cacheCreationInputTokens,
                   cacheCreation1h: a.cacheCreation1h + b.cacheCreation1h,
                   cacheCreation5m: a.cacheCreation5m + b.cacheCreation5m)
    }
}

public struct APIRetry: Equatable, Sendable {
    public var attempt: Int
    public var maxRetries: Int
    public var retryDelayMs: Int
    public var errorStatus: Int?
    public var error: String?
}

/// Một dòng stdout của `claude -p --output-format stream-json --verbose`.
/// Field lạ bị bỏ qua; loại event chưa biết thành `.other`.
public enum StreamEvent: Equatable, Sendable {
    case systemInit(SystemInit)
    case assistant(MessageEvent)
    case user(MessageEvent)
    /// Đoạn chữ đang stream (`stream_event` có `text_delta`, cần `--include-partial-messages`).
    case streamDelta(text: String, parentToolUseId: String?)
    case result(ResultEvent)
    case apiRetry(APIRetry)
    /// Trả lời của `control_request` (ví dụ interrupt).
    case controlResponse(requestId: String, subtype: String, error: String?)
    case other(type: String, subtype: String?, raw: JSONValue)

    /// session_id nếu event có.
    public var sessionId: String? {
        switch self {
        case .systemInit(let e): return e.sessionId
        case .assistant(let m), .user(let m): return m.sessionId
        case .result(let r): return r.sessionId
        case .other(_, _, let raw): return raw["session_id"]?.stringValue
        default: return nil
        }
    }

    /// Giải mã một dòng. Trả nil nếu dòng rỗng hoặc không phải object JSON.
    public static func parse(line: String) -> StreamEvent? {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let v = JSONValue.parse(trimmed), v.objectValue != nil else { return nil }
        return parse(v)
    }

    public static func parse(_ v: JSONValue) -> StreamEvent {
        let type = v["type"]?.stringValue ?? ""
        let subtype = v["subtype"]?.stringValue
        let sid = v["session_id"]?.stringValue
        switch (type, subtype ?? "") {
        case ("system", "init"):
            let servers = (v["mcp_servers"]?.arrayValue ?? []).map {
                MCPServerStatus(name: $0["name"]?.stringValue ?? "", status: $0["status"]?.stringValue ?? "")
            }
            return .systemInit(SystemInit(
                sessionId: sid,
                model: v["model"]?.stringValue,
                cwd: v["cwd"]?.stringValue,
                tools: (v["tools"]?.arrayValue ?? []).compactMap(\.stringValue),
                mcpServers: servers,
                capabilities: (v["capabilities"]?.arrayValue ?? []).compactMap(\.stringValue),
                permissionMode: v["permissionMode"]?.stringValue,
                claudeCodeVersion: v["claude_code_version"]?.stringValue))
        case ("system", "api_retry"):
            return .apiRetry(APIRetry(
                attempt: v["attempt"]?.intValue ?? 0,
                maxRetries: v["max_retries"]?.intValue ?? 0,
                retryDelayMs: v["retry_delay_ms"]?.intValue ?? 0,
                errorStatus: v["error_status"]?.intValue,
                error: v["error"]?.stringValue))
        case ("assistant", _), ("user", _):
            let msg = v["message"]
            let content: [ContentBlock]
            if let s = msg?["content"]?.stringValue {
                content = [.text(s)]
            } else {
                content = (msg?["content"]?.arrayValue ?? []).map(ContentBlock.parse)
            }
            let m = MessageEvent(id: msg?["id"]?.stringValue,
                                 model: msg?["model"]?.stringValue,
                                 content: content,
                                 parentToolUseId: v["parent_tool_use_id"]?.stringValue,
                                 sessionId: sid,
                                 usage: msg?["usage"]?.objectValue == nil ? nil : TokenUsage(msg?["usage"]))
            return type == "assistant" ? .assistant(m) : .user(m)
        case ("stream_event", _):
            let delta = v["event"]?["delta"]
            if delta?["type"]?.stringValue == "text_delta", let t = delta?["text"]?.stringValue {
                return .streamDelta(text: t, parentToolUseId: v["parent_tool_use_id"]?.stringValue)
            }
            return .other(type: type, subtype: v["event"]?["type"]?.stringValue, raw: v)
        case ("result", _):
            return .result(ResultEvent(
                subtype: subtype ?? "",
                isError: v["is_error"]?.boolValue ?? false,
                text: v["result"]?.stringValue ?? "",
                totalCostUSD: v["total_cost_usd"]?.doubleValue,
                sessionId: sid,
                durationMs: v["duration_ms"]?.intValue,
                numTurns: v["num_turns"]?.intValue,
                usage: v["usage"]))
        case ("control_response", _):
            let r = v["response"]
            return .controlResponse(requestId: r?["request_id"]?.stringValue ?? "",
                                    subtype: r?["subtype"]?.stringValue ?? "",
                                    error: r?["error"]?.stringValue)
        default:
            return .other(type: type, subtype: subtype, raw: v)
        }
    }
}
