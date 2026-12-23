import Foundation

/// `CLAUDETEAM_THREAD_ID` của mỗi phiên. Orchestrator: `orch:<projectId>`; thread con: id của hàng `threads`.
public enum ThreadIdentity {
    public static let orchestratorPrefix = "orch:"

    public static func orchestrator(projectId: String) -> String { orchestratorPrefix + projectId }

    public static func isOrchestrator(_ threadId: String) -> Bool { threadId.hasPrefix(orchestratorPrefix) }

    /// Conversations of the EKX window (`ekx:<uuid>`): no project, and only the wiki tool.
    public static let wikiPrefix = "ekx:"

    public static func isWiki(_ threadId: String) -> Bool { threadId.hasPrefix(wikiPrefix) }

    /// App tools a wiki conversation may call.
    public static let wikiTools: Set<String> = ["ekx_read", "permission_prompt", "ping_app"]

    /// Project của orchestrator; nil nếu không phải orchestrator.
    public static func projectId(ofOrchestrator threadId: String) -> String? {
        isOrchestrator(threadId) ? String(threadId.dropFirst(orchestratorPrefix.count)) : nil
    }

    /// Tool sửa file: orchestrator không được dùng (app từ chối, không bỏ tool khỏi danh sách để giữ cache).
    public static let fileEditTools: Set<String> = ["Edit", "Write", "MultiEdit", "NotebookEdit"]

    /// Tool đọc/tìm/chạy lệnh/lấy web: orchestrator không tự dùng, giao thread (người dùng 2026-12-12: đọc code làm phình
    /// context orchestrator). Phiên orchestrator chạy với rule `ask` cho các tool này (`SessionFactory.orchestratorSettings`)
    /// để mọi lời gọi, kể cả đọc trong thư mục project, đi qua `permission_prompt`; app từ chối ở đây.
    public static let orchestratorDelegatedTools: [String] = ["Read", "Glob", "Grep", "Bash", "WebFetch", "WebSearch"]

    /// Thư mục app chép file người dùng đính kèm (`Attachments.stash`). Orchestrator vẫn được Read file ở đây.
    public static let attachmentsMarker = "/.claudeteam/attachments/"

    /// Chính sách theo vai trò cho `PermissionBroker`.
    public static func rolePolicy(threadId: String, toolName: String, input: JSONValue = [:]) -> String? {
        if isWiki(threadId) {
            return "This conversation only looks things up in EKX with ekx_read; \(toolName) is not available here. Tell the user what you cannot do."
        }
        guard isOrchestrator(threadId) else { return nil }
        if fileEditTools.contains(toolName) {
            return "The orchestrator does not edit files. Delegate the change to a child thread with spawn_thread, or tell the user what needs to change."
        }
        if orchestratorDelegatedTools.contains(toolName) {
            if toolName == "Read", let path = input["file_path"]?.stringValue,
               URL(fileURLWithPath: path).standardizedFileURL.path.contains(attachmentsMarker) {
                return nil
            }
            return "The orchestrator does not read, search or fetch content itself (\(toolName) is blocked) so its context stays small. "
                + "Delegate this to a child thread with spawn_thread (mode research to only read and report) and ask it for a short summary; "
                + "for an existing thread use message_thread. Do not try other tools to read it."
        }
        if toolName.hasPrefix(ChromeDevToolsConfig.toolPrefix) {
            return "The orchestrator does not browse pages itself (\(toolName) is blocked). Delegate it to a child thread with spawn_thread; that thread has the Chrome tools."
        }
        return nil
    }
}
