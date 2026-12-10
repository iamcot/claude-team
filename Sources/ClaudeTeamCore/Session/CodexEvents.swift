import Foundation

/// TOML literals for `codex -c key=value` (codex parses the value as TOML, and falls back to a raw string only when
/// parsing fails, so every app value is passed as a proper TOML literal).
public enum TOML {
    /// Basic string with escapes: quotes, backslashes, newlines and control characters.
    public static func string(_ s: String) -> String {
        var out = "\""
        for u in s.unicodeScalars {
            switch u {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            default:
                if u.value < 0x20 || u.value == 0x7F {
                    out += String(format: "\\u%04X", u.value)
                } else {
                    out.unicodeScalars.append(u)
                }
            }
        }
        return out + "\""
    }

    public static func array(_ items: [String]) -> String {
        "[" + items.map(string).joined(separator: ", ") + "]"
    }
}

/// Turns the JSONL of `codex exec --json` into the app's `StreamEvent`s (the claude stream-json model), so `ChatLog`,
/// `ChatSession` and `ThreadManager` need no Codex-specific code. One translator per turn (per process).
///
/// Codex events (codex-rs/exec/src/exec_events.rs): `thread.started {thread_id}`, `turn.started`,
/// `turn.completed {usage}`, `turn.failed {error}`, `item.started|item.updated|item.completed {item}`,
/// `error {message}`. Item types: agent_message, reasoning, command_execution, file_change, mcp_tool_call,
/// web_search, todo_list, error (and collab_tool_call, ignored).
public struct CodexTranslator: Sendable {
    public let cwd: String
    public let model: String?
    public private(set) var threadId: String?
    /// The turn ended (`turn.completed` or `turn.failed`): the host does not synthesise a result.
    public private(set) var turnEnded = false
    /// Last fatal `error` message (used when the process exits without ending the turn).
    public private(set) var lastError: String?
    private var lastAgentText = ""
    private var startedTools: Set<String> = []
    private let startedAt = Date()

    public init(cwd: String, model: String?, threadId: String? = nil) {
        self.cwd = cwd
        self.model = model
        self.threadId = threadId
    }

    public mutating func translate(line: String) -> [StreamEvent] {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let v = JSONValue.parse(trimmed), v.objectValue != nil else { return [] }
        return translate(v)
    }

    public mutating func translate(_ v: JSONValue) -> [StreamEvent] {
        switch v["type"]?.stringValue ?? "" {
        case "thread.started":
            if let id = v["thread_id"]?.stringValue, !id.isEmpty { threadId = id }
            return [.systemInit(SystemInit(sessionId: threadId, model: model, cwd: cwd, tools: [], mcpServers: [],
                                           capabilities: [], permissionMode: nil, claudeCodeVersion: nil))]
        case "turn.completed":
            turnEnded = true
            return [.result(ResultEvent(subtype: "success", isError: false, text: lastAgentText, totalCostUSD: nil,
                                        sessionId: threadId, durationMs: elapsedMs, numTurns: 1,
                                        usage: Self.claudeUsage(v["usage"])))]
        case "turn.failed":
            turnEnded = true
            let msg = v["error"]?["message"]?.stringValue ?? lastError ?? "Codex turn failed."
            return [failure(msg)]
        case "error":
            let msg = v["message"]?.stringValue ?? "Codex error"
            lastError = msg
            return [Self.notice(msg)]
        case "item.started":
            return item(v["item"], completed: false)
        case "item.completed":
            return item(v["item"], completed: true)
        default:
            // turn.started, item.updated (todo list progress, streaming command output): nothing to show.
            return []
        }
    }

    /// Result for a turn that ended without `turn.completed` (process killed, interrupted, crashed).
    /// `interrupted`: the user pressed Stop (shown as "Turn stopped.").
    public func syntheticEnd(interrupted: Bool, exitCode: Int32, stderrTail: String) -> StreamEvent {
        if interrupted {
            return .result(ResultEvent(subtype: "error_during_execution", isError: true, text: "", totalCostUSD: nil,
                                       sessionId: threadId, durationMs: elapsedMs, numTurns: 1, usage: nil))
        }
        var msg = lastError ?? "codex exited (code \(exitCode)) before the turn finished."
        if lastError == nil, !stderrTail.isEmpty { msg += "\n" + stderrTail }
        return failure(msg)
    }

    /// Status-line note (non-fatal errors, reconnects): `ChatSession` shows `.other(type: "codex.notice")`.
    public static func notice(_ text: String) -> StreamEvent {
        .other(type: "codex.notice", subtype: nil, raw: ["message": .string(text)])
    }

    // MARK: - Items

    private mutating func item(_ item: JSONValue?, completed: Bool) -> [StreamEvent] {
        guard let item else { return [] }
        let id = item["id"]?.stringValue ?? UUID().uuidString
        switch item["type"]?.stringValue ?? "" {
        case "agent_message":
            guard completed, let text = item["text"]?.stringValue, !text.isEmpty else { return [] }
            lastAgentText = text
            return [assistant(id: id, [.text(text)])]
        case "command_execution":
            let input: JSONValue = ["command": .string(item["command"]?.stringValue ?? "")]
            var out = startTool(id: id, name: "Bash", input: input)
            if completed {
                let status = item["status"]?.stringValue ?? "completed"
                let code = item["exit_code"]?.intValue
                let failed = status != "completed" || (code != nil && code != 0)
                out.append(toolResult(id: id, item["aggregated_output"]?.stringValue ?? "", isError: failed))
            }
            return out
        case "file_change":
            guard completed else { return [] }
            let failed = item["status"]?.stringValue == "failed"
            var out: [StreamEvent] = []
            for (i, change) in (item["changes"]?.arrayValue ?? []).enumerated() {
                let cid = "\(id):\(i)"
                let name: String
                switch change["kind"]?.stringValue {
                case "add": name = "Write"
                case "delete": name = "Delete"
                default: name = "Edit"
                }
                let path = absolute(change["path"]?.stringValue ?? "")
                out += startTool(id: cid, name: name, input: ["file_path": .string(path)])
                out.append(toolResult(id: cid, failed ? "failed" : "applied", isError: failed))
            }
            return out
        case "mcp_tool_call":
            let server = item["server"]?.stringValue ?? "mcp"
            let tool = item["tool"]?.stringValue ?? "tool"
            let args = item["arguments"] ?? .object([:])
            var out = startTool(id: id, name: "mcp__\(server)__\(tool)", input: args.objectValue == nil ? [:] : args)
            if completed {
                let err = item["error"]?["message"]?.stringValue
                let failed = item["status"]?.stringValue == "failed" || err != nil
                let text = err ?? ContentBlock.flattenText(item["result"]?["content"])
                out.append(toolResult(id: id, text, isError: failed))
            }
            return out
        case "web_search":
            var out = startTool(id: id, name: "WebSearch", input: ["query": .string(item["query"]?.stringValue ?? "")])
            if completed { out.append(toolResult(id: id, "", isError: false)) }
            return out
        case "todo_list":
            let steps = item["items"]?.arrayValue ?? []
            let done = steps.filter { $0["completed"]?.boolValue == true }.count
            var out = startTool(id: id, name: "Plan", input: ["description": .string("\(done)/\(steps.count) steps done")])
            if completed { out.append(toolResult(id: id, "", isError: false)) }
            return out
        case "error":
            guard let msg = item["message"]?.stringValue, !msg.isEmpty else { return [] }
            return [Self.notice(msg)]
        default:
            // reasoning (not shown, like claude's thinking), collab_tool_call.
            return []
        }
    }

    private mutating func startTool(id: String, name: String, input: JSONValue) -> [StreamEvent] {
        guard !startedTools.contains(id) else { return [] }
        startedTools.insert(id)
        return [assistant(id: id, [.toolUse(id: id, name: name, input: input)])]
    }

    private func assistant(id: String, _ content: [ContentBlock]) -> StreamEvent {
        .assistant(MessageEvent(id: id, model: model, content: content, parentToolUseId: nil, sessionId: threadId))
    }

    private func toolResult(id: String, _ text: String, isError: Bool) -> StreamEvent {
        .user(MessageEvent(id: nil, model: nil, content: [.toolResult(toolUseId: id, content: text, isError: isError)],
                           parentToolUseId: nil, sessionId: threadId))
    }

    private func failure(_ msg: String) -> StreamEvent {
        .result(ResultEvent(subtype: "error", isError: true, text: msg, totalCostUSD: nil, sessionId: threadId,
                            durationMs: elapsedMs, numTurns: 1, usage: nil))
    }

    private func absolute(_ path: String) -> String {
        guard !path.isEmpty, !path.hasPrefix("/") else { return path }
        return (cwd as NSString).appendingPathComponent(path)
    }

    private var elapsedMs: Int { Int(Date().timeIntervalSince(startedAt) * 1000) }

    /// Codex usage → claude-shaped usage (`TokenUsage(_:)`). OpenAI's `input_tokens` includes the cached tokens.
    static func claudeUsage(_ u: JSONValue?) -> JSONValue? {
        guard let u, u.objectValue != nil else { return nil }
        let input = u["input_tokens"]?.intValue ?? 0
        let cached = u["cached_input_tokens"]?.intValue ?? 0
        let written = u["cache_write_input_tokens"]?.intValue ?? 0
        return [
            "input_tokens": .number(Double(max(0, input - cached - written))),
            "output_tokens": .number(Double(u["output_tokens"]?.intValue ?? 0)),
            "cache_read_input_tokens": .number(Double(cached)),
            "cache_creation_input_tokens": .number(Double(written)),
        ]
    }
}
