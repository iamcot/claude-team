import Foundation

/// Xử lý lời gọi từ `claudeteam-mcp` qua socket. Kiểm vai trò theo `thread_id`.
public final class AppRouter: @unchecked Sendable {
    public let broker: PermissionBroker

    /// Thread tools (spawn_thread, list_threads, report…), answered by the app on the main actor. nil result = not handled.
    public typealias ThreadToolHandler = @Sendable (_ method: String, _ params: JSONValue, _ threadId: String) async
        -> Result<JSONValue, AppSocketError>?
    public var threadTools: ThreadToolHandler?

    public init(broker: PermissionBroker, threadTools: ThreadToolHandler? = nil) {
        self.broker = broker
        self.threadTools = threadTools
    }

    public var dispatcher: AppDispatcher {
        // Giữ router mạnh: server giữ dispatcher, router không giữ server nên không có vòng tham chiếu.
        { method, params, threadId in
            await self.handle(method: method, params: params, threadId: threadId)
        }
    }

    /// Tool chỉ orchestrator được gọi.
    public static let orchestratorOnly: Set<String> = [
        "spawn_thread", "list_threads", "message_thread", "read_thread", "close_thread", "memory_write",
        "incident_open", "request_review",
    ]
    /// Tool chỉ thread con được gọi.
    public static let childOnly: Set<String> = ["report", "review_checks", "browser", "terminal"]

    public func handle(method: String, params: JSONValue, threadId: String) async -> Result<JSONValue, AppSocketError> {
        let isOrch = ThreadIdentity.isOrchestrator(threadId)
        if Self.orchestratorOnly.contains(method) && !isOrch { return .failure(AppSocketError("not_allowed_for_role")) }
        if Self.childOnly.contains(method) && isOrch { return .failure(AppSocketError("not_allowed_for_role")) }

        if ThreadIdentity.isWiki(threadId) && !ThreadIdentity.wikiTools.contains(method) {
            return .failure(AppSocketError("not_allowed_for_role"))
        }

        switch method {
        case "ping_app":
            return .success(.string("pong from app: \(params["note"]?.stringValue ?? "")"))
        case "permission_prompt":
            let tool = params["tool_name"]?.stringValue ?? "?"
            let result = await broker.ask(threadId: threadId, toolName: tool, input: params["input"] ?? .object([:]))
            return .success(result)
        default:
            if let tools = threadTools, let r = await tools(method, params, threadId) { return r }
            if ClaudeTeamTools.names.contains(method) {
                return .failure(AppSocketError("\(method) is not available in this version yet. Tell the user what needs to be done."))
            }
            return .failure(AppSocketError("unknown_method: \(method)"))
        }
    }
}
