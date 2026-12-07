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
            return "Orchestrator không sửa file. Hãy giao việc sửa code cho một thread con bằng spawn_thread, hoặc nói người dùng biết cần sửa gì."
        }
        return nil
    }
}
