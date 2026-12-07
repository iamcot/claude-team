import Foundation

/// Danh sách tool MCP cố định, cùng thứ tự cho MỌI phiên claude (orchestrator và thread con),
/// để phần định nghĩa tool trong prefix được cache dùng chung. KHÔNG đưa timestamp/id vào mô tả.
/// Quyền theo vai trò do app kiểm tra qua `thread_id` (lỗi `not_allowed_for_role`).
public enum ClaudeTeamTools {
    private static func tool(_ name: String, _ description: String,
                             _ properties: [String: JSONValue] = [:], required: [String] = []) -> JSONValue {
        var schema: [String: JSONValue] = ["type": "object", "properties": .object(properties)]
        if !required.isEmpty { schema["required"] = .array(required.map { .string($0) }) }
        return ["name": .string(name), "description": .string(description), "inputSchema": .object(schema)]
    }

    private static let str: JSONValue = ["type": "string"]
    private static let int: JSONValue = ["type": "integer"]
    private static func enumStr(_ v: [String]) -> JSONValue {
        ["type": "string", "enum": .array(v.map { .string($0) })]
    }

    /// Tên các tool, đúng thứ tự trong `all`.
    public static var names: [String] { all.compactMap { $0["name"]?.stringValue } }

    public static let all: [JSONValue] = [
        tool("ping_app", "Kiểm tra kết nối tới app ClaudeTeam. Gọi khi được yêu cầu ping app.",
             ["note": str]),
        tool("permission_prompt", "Đích của --permission-prompt-tool: hỏi người dùng qua app.",
             ["tool_name": str, "input": ["type": "object"], "tool_use_id": str],
             required: ["tool_name", "input"]),
        tool("spawn_thread", "Chỉ orchestrator. Tạo thread con. mode=code: worktree + branch riêng, được sửa, commit, push branch; mode=research: chỉ đọc trong folder project. model: alias (haiku, sonnet, opus, fable) hoặc tên đầy đủ; bỏ trống thì dùng model mặc định của project. Việc rõ đặc tả, đơn giản thì nên giao sonnet cho rẻ.",
             ["title": str, "prompt": str, "mode": enumStr(["code", "research"]), "base_branch": str, "model": str],
             required: ["title", "prompt", "mode"]),
        tool("list_threads", "Chỉ orchestrator. Liệt kê thread của project và trạng thái, lọc theo status nếu có.",
             ["status": enumStr(["queued", "running", "needs_you", "review_ready", "done", "failed"])]),
        tool("message_thread", "Chỉ orchestrator. Gửi thêm chỉ dẫn cho thread con. Idle thì gửi ngay, bận thì xếp hàng, đang chờ quyền thì từ chối.",
             ["thread_id": str, "text": str], required: ["thread_id", "text"]),
        tool("read_thread", "Chỉ orchestrator. Đọc kết quả cuối của thread con (đã cắt ngắn).",
             ["thread_id": str, "last_n": int], required: ["thread_id"]),
        tool("close_thread", "Chỉ orchestrator. Đánh dấu thread con là xong.",
             ["thread_id": str, "note": str], required: ["thread_id"]),
        tool("report", "Chỉ thread con. Báo chủ động cho orchestrator (bị chặn, cần quyết định).",
             ["summary": str, "status": enumStr(["blocked", "needs_decision", "progress", "done"])],
             required: ["summary", "status"]),
        tool("memory_read", "Đọc ghi chú dài hạn của project. Không có path thì liệt kê các file.",
             ["path": str]),
        tool("memory_write", "Chỉ orchestrator. Ghi ghi chú dài hạn của project.",
             ["path": str, "content": str], required: ["path", "content"]),
    ]
}
