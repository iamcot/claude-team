import Foundation

/// Một tool call hiện gọn trong lượt assistant.
public struct ToolCallItem: Equatable, Sendable, Identifiable {
    public enum Status: Equatable, Sendable { case running, done, error }
    public var id: String
    public var name: String
    public var summary: String
    public var status: Status

    public init(id: String, name: String, summary: String, status: Status = .running) {
        self.id = id; self.name = name; self.summary = summary; self.status = status
    }
}

/// Một mục trong khung chat. Nội dung chat không lưu DB: dựng từ stream hoặc từ transcript.
public struct ChatItem: Equatable, Sendable, Identifiable {
    public enum Kind: Equatable, Sendable {
        case user
        case assistant
        /// Thẻ xin quyền (xem `permission`).
        case permission
        /// `[thread-report …]` do app gửi vào orchestrator.
        case threadReport
        /// `[handoff]` mở phiên mới.
        case handoff
        /// Thông báo của app (đổi model, mở phiên mới…).
        case info
        /// Lỗi (process chết, lỗi API, lỗi đăng nhập/proxy).
        case error
    }

    public let id: String
    public var kind: Kind
    public var text: String
    public var toolCalls: [ToolCallItem]
    public var streaming: Bool
    public var time: Date
    public var permission: PermissionAsk?
    /// Kết quả của thẻ quyền; nil = đang chờ người dùng.
    public var permissionOutcome: PermissionOutcome?
    public var attributes: [String: String]
    /// Files attached to a user message (absolute paths).
    public var attachments: [String]

    public init(kind: Kind, text: String = "", toolCalls: [ToolCallItem] = [], streaming: Bool = false,
                time: Date = Date(), permission: PermissionAsk? = nil,
                permissionOutcome: PermissionOutcome? = nil, attributes: [String: String] = [:],
                attachments: [String] = [], id: String = UUID().uuidString) {
        self.attachments = attachments
        self.id = id; self.kind = kind; self.text = text; self.toolCalls = toolCalls
        self.streaming = streaming; self.time = time; self.permission = permission
        self.permissionOutcome = permissionOutcome; self.attributes = attributes
    }
}

/// Tóm tắt tham số tool cho một dòng (không chứa nội dung file).
public enum ToolSummary {
    public static func summarize(name: String, input: JSONValue) -> String {
        for key in ["command", "file_path", "path", "pattern", "url", "query", "sparql", "title", "description", "note", "prompt"] {
            if let v = input[key]?.stringValue, !v.isEmpty {
                let one = v.replacingOccurrences(of: "\n", with: " ⏎ ")
                return one.count > 160 ? String(one.prefix(160)) + "…" : one
            }
        }
        return ""
    }

    /// `mcp__claudeteam__spawn_thread` → `spawn_thread`; tool thường giữ nguyên.
    public static func displayName(_ name: String) -> String {
        if let wiki = WikiTools.label(name) { return wiki }
        guard name.hasPrefix("mcp__") else { return name }
        let parts = name.components(separatedBy: "__")
        return parts.count >= 3 ? parts[2...].joined(separator: "__") : name
    }
}

/// Khối vai trò gửi kèm tin người dùng đầu tiên của phiên mới (giữ system prompt giống nhau để dùng chung cache).
public enum RoleBlock {
    public static let open = "<claudeteam-role>"
    public static let close = "</claudeteam-role>"

    public static func wrap(_ role: String, text: String) -> String {
        open + "\n" + role + "\n" + close + "\n\n" + text
    }

    /// Bỏ khối vai trò ở đầu (nếu có).
    public static func strip(_ text: String) -> String {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.hasPrefix(open), let r = t.range(of: close) else { return text }
        return String(t[r.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Chữ hiển thị cho tin người dùng: bỏ `[now …]` rồi bỏ khối vai trò.
    public static func display(_ raw: String) -> String {
        strip(NowStamp.strip(raw))
    }
}
