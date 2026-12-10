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

/// Turns `codex app-server` notifications (JSON-RPC, camelCase, v2 protocol in
/// codex-rs/app-server-protocol/src/protocol/v2) into the app's `StreamEvent`s (the claude stream-json model), so
/// `ChatLog`, `ChatSession` and `ThreadManager` need no Codex-specific code. One translator per thread process.
///
/// Mapping: `item/agentMessage/delta` → `streamDelta`; `item/completed` agentMessage → assistant text;
/// commandExecution → `Bash`; fileChange → `Write`/`Edit`/`Delete` (absolute paths, so file chips show);
/// mcpToolCall → `mcp__<server>__<tool>`; webSearch → `WebSearch`; plan → `Plan`; `turn/completed` → `result`
/// (usage from `thread/tokenUsage/updated`: OpenAI's `inputTokens` include the cached ones).
public struct CodexTranslator: Sendable {
    public let cwd: String
    public private(set) var model: String?
    public private(set) var threadId: String?
    /// Id of the running turn (from `turn/start`'s answer or `turn/started`).
    public private(set) var turnId: String?
    /// Last fatal `error` message of the running turn.
    public private(set) var lastError: String?
    private var lastAgentText = ""
    private var startedTools: Set<String> = []
    /// Paths of file-change items, for `item/fileChange/requestApproval` (which only names the item).
    private var filePaths: [String: [(kind: String, path: String)]] = [:]
    private var totalUsage: JSONValue?
    private var usageAtTurnStart: JSONValue?
    private var turnStartedAt = Date()

    public init(cwd: String, model: String?, threadId: String? = nil) {
        self.cwd = cwd
        self.model = model
        self.threadId = threadId
    }

    /// `thread/start` or `thread/resume` answered: the thread is ready.
    public mutating func threadReady(_ result: JSONValue) -> StreamEvent {
        if let id = result["thread"]?["id"]?.stringValue, !id.isEmpty { threadId = id }
        if let m = result["model"]?.stringValue, !m.isEmpty { model = m }
        return .systemInit(SystemInit(sessionId: threadId, model: model, cwd: cwd, tools: [], mcpServers: [],
                                      capabilities: [], permissionMode: result["approvalPolicy"]?.stringValue,
                                      claudeCodeVersion: nil))
    }

    /// A turn was requested (before the server answers).
    public mutating func turnRequested() {
        turnId = nil
        lastError = nil
        lastAgentText = ""
        usageAtTurnStart = totalUsage
        turnStartedAt = Date()
    }

    public mutating func setTurnId(_ id: String?) {
        if let id, !id.isEmpty { turnId = id }
    }

    public mutating func notification(method: String, params: JSONValue) -> [StreamEvent] {
        switch method {
        case "turn/started":
            setTurnId(params["turn"]?["id"]?.stringValue)
            return []
        case "turn/completed":
            return [endTurn(params["turn"] ?? .object([:]))]
        case "item/agentMessage/delta":
            guard let d = params["delta"]?.stringValue, !d.isEmpty else { return [] }
            return [.streamDelta(text: d, parentToolUseId: nil)]
        case "item/started":
            return item(params["item"], completed: false)
        case "item/completed":
            return item(params["item"], completed: true)
        case "thread/tokenUsage/updated":
            totalUsage = params["tokenUsage"]?["total"]
            return []
        case "error":
            let msg = params["error"]?["message"]?.stringValue ?? "Codex error"
            if params["willRetry"]?.boolValue == true { return [Self.notice(msg + " (retrying…)")] }
            lastError = msg
            return [Self.notice(msg)]
        default:
            return []
        }
    }

    /// Result for a turn that never got `turn/completed` (the process died, `turn/start` was refused).
    public mutating func failedTurn(_ message: String) -> StreamEvent {
        let r = failure(message)
        turnId = nil
        return r
    }

    /// Status-line note (retries, non-fatal errors): `ChatSession` shows `.other(type: "codex.notice")`.
    public static func notice(_ text: String) -> StreamEvent {
        .other(type: "codex.notice", subtype: nil, raw: ["message": .string(text)])
    }

    /// Tool name and input for the app's permission broker (`PermissionBroker.ask`), from an approval request.
    public func approvalTool(method: String, params: JSONValue) -> (name: String, input: JSONValue)? {
        switch method {
        case "item/commandExecution/requestApproval":
            return ("Bash", ["command": .string(params["command"]?.stringValue ?? "")])
        case "item/fileChange/requestApproval":
            let changes = filePaths[params["itemId"]?.stringValue ?? ""] ?? []
            // One card for the whole patch: the first file decides the summary and the "outside the project" check.
            if let grant = params["grantRoot"]?.stringValue, !grant.isEmpty {
                return ("Write", ["file_path": .string(absolute(grant))])
            }
            guard let first = changes.first else { return ("Edit", ["file_path": .string(cwd)]) }
            let outside = changes.first { !$0.path.hasPrefix(cwd) } ?? first
            return (outside.kind == "add" ? "Write" : "Edit", ["file_path": .string(outside.path)])
        default:
            return nil
        }
    }

    // MARK: - Internal

    private mutating func endTurn(_ turn: JSONValue) -> StreamEvent {
        let status = turn["status"]?.stringValue ?? "completed"
        defer { turnId = nil }
        switch status {
        case "interrupted":
            return .result(ResultEvent(subtype: "error_during_execution", isError: true, text: "", totalCostUSD: nil,
                                       sessionId: threadId, durationMs: durationMs(turn), numTurns: 1, usage: turnUsage()))
        case "failed":
            return failure(turn["error"]?["message"]?.stringValue ?? lastError ?? "Codex turn failed.")
        default:
            return .result(ResultEvent(subtype: "success", isError: false, text: lastAgentText, totalCostUSD: nil,
                                       sessionId: threadId, durationMs: durationMs(turn), numTurns: 1, usage: turnUsage()))
        }
    }

    private mutating func item(_ item: JSONValue?, completed: Bool) -> [StreamEvent] {
        guard let item else { return [] }
        let id = item["id"]?.stringValue ?? UUID().uuidString
        switch item["type"]?.stringValue ?? "" {
        case "agentMessage":
            guard completed, let text = item["text"]?.stringValue, !text.isEmpty else { return [] }
            lastAgentText = text
            return [assistant(id: id, [.text(text)])]
        case "commandExecution":
            let input: JSONValue = ["command": .string(item["command"]?.stringValue ?? "")]
            var out = startTool(id: id, name: "Bash", input: input)
            if completed {
                let status = item["status"]?.stringValue ?? "completed"
                let code = item["exitCode"]?.intValue
                let failed = status != "completed" || (code != nil && code != 0)
                out.append(toolResult(id: id, item["aggregatedOutput"]?.stringValue ?? "", isError: failed))
            }
            return out
        case "fileChange":
            let changes: [(kind: String, path: String)] = (item["changes"]?.arrayValue ?? []).map { c in
                // `kind` is tagged ({"type":"add"}); accept a bare string too.
                let kind = c["kind"]?["type"]?.stringValue ?? c["kind"]?.stringValue ?? "update"
                return (kind, absolute(c["path"]?.stringValue ?? ""))
            }
            filePaths[id] = changes
            guard completed else { return [] }
            let status = item["status"]?.stringValue ?? "completed"
            let failed = status != "completed"
            var out: [StreamEvent] = []
            for (i, change) in changes.enumerated() {
                let cid = "\(id):\(i)"
                let name = change.kind == "add" ? "Write" : change.kind == "delete" ? "Delete" : "Edit"
                out += startTool(id: cid, name: name, input: ["file_path": .string(change.path)])
                out.append(toolResult(id: cid, failed ? status : "applied", isError: failed))
            }
            filePaths[id] = nil
            return out
        case "mcpToolCall":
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
        case "webSearch":
            var out = startTool(id: id, name: "WebSearch", input: ["query": .string(item["query"]?.stringValue ?? "")])
            if completed { out.append(toolResult(id: id, "", isError: false)) }
            return out
        case "plan":
            guard completed else { return [] }
            let first = (item["text"]?.stringValue ?? "").split(separator: "\n").first.map(String.init) ?? "Plan"
            var out = startTool(id: id, name: "Plan", input: ["description": .string(first)])
            out.append(toolResult(id: id, "", isError: false))
            return out
        default:
            // userMessage (the app already shows it), reasoning (not shown, like claude's thinking), the rest.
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
                            durationMs: Int(Date().timeIntervalSince(turnStartedAt) * 1000), numTurns: 1,
                            usage: turnUsage()))
    }

    private func absolute(_ path: String) -> String {
        guard !path.isEmpty, !path.hasPrefix("/") else { return path }
        return (cwd as NSString).appendingPathComponent(path)
    }

    private func durationMs(_ turn: JSONValue) -> Int {
        turn["durationMs"]?.intValue ?? Int(Date().timeIntervalSince(turnStartedAt) * 1000)
    }

    /// Tokens of the turn = running thread total now − total when the turn started, claude-shaped.
    private func turnUsage() -> JSONValue? {
        guard let now = totalUsage else { return nil }
        func v(_ u: JSONValue?, _ k: String) -> Int { u?[k]?.intValue ?? 0 }
        let base = usageAtTurnStart
        let input = v(now, "inputTokens") - v(base, "inputTokens")
        let cached = v(now, "cachedInputTokens") - v(base, "cachedInputTokens")
        let written = v(now, "cacheWriteInputTokens") - v(base, "cacheWriteInputTokens")
        let output = v(now, "outputTokens") - v(base, "outputTokens")
        return [
            "input_tokens": .number(Double(max(0, input - cached - written))),
            "output_tokens": .number(Double(max(0, output))),
            "cache_read_input_tokens": .number(Double(max(0, cached))),
            "cache_creation_input_tokens": .number(Double(max(0, written))),
        ]
    }
}
