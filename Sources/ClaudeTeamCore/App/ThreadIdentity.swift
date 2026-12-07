import Foundation

/// `CLAUDETEAM_THREAD_ID` của mỗi phiên. Orchestrator: `orch:<projectId>`; thread con: id của hàng `threads`.
public enum ThreadIdentity {
    public static let orchestratorPrefix = "orch:"

    public static func orchestrator(projectId: String) -> String { orchestratorPrefix + projectId }

    public static func isOrchestrator(_ threadId: String) -> Bool { threadId.hasPrefix(orchestratorPrefix) }

    /// Project của orchestrator; nil nếu không phải orchestrator.
    public static func projectId(ofOrchestrator threadId: String) -> String? {
        isOrchestrator(threadId) ? String(threadId.dropFirst(orchestratorPrefix.count)) : nil
    }

    /// Tool sửa file: orchestrator không được dùng (app từ chối, không bỏ tool khỏi danh sách để giữ cache).
    public static let fileEditTools: Set<String> = ["Edit", "Write", "MultiEdit", "NotebookEdit"]

    /// Chính sách theo vai trò cho `PermissionBroker`.
    public static func rolePolicy(threadId: String, toolName: String) -> String? {
        if isOrchestrator(threadId), fileEditTools.contains(toolName) {
            return "The orchestrator does not edit files. Delegate code changes to a child thread with spawn_thread, or tell the user what needs to change."
        }
        return nil
    }
}
