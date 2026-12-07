import Foundation

/// Quy tắc "Luôn cho phép": theo tên tool; riêng Bash thêm tiền tố lệnh (từ đầu tiên).
/// Lưu trong bảng `permissions` dạng chuỗi `pattern`: `Read`, `Bash(git)`.
public struct ToolRule: Equatable, Hashable, Sendable {
    public var tool: String
    public var commandPrefix: String?

    public init(tool: String, commandPrefix: String? = nil) {
        self.tool = tool; self.commandPrefix = commandPrefix
    }

    public var pattern: String {
        commandPrefix.map { "\(tool)(\($0))" } ?? tool
    }

    /// Nhãn trên nút: `Bash(git …)`.
    public var label: String {
        commandPrefix.map { "\(tool)(\($0) …)" } ?? tool
    }

    public init?(pattern: String) {
        let p = pattern.trimmingCharacters(in: .whitespaces)
        guard !p.isEmpty else { return nil }
        if let open = p.firstIndex(of: "("), p.hasSuffix(")") {
            let tool = String(p[..<open])
            let inner = String(p[p.index(after: open)..<p.index(before: p.endIndex)])
            guard !tool.isEmpty, !inner.isEmpty else { return nil }
            self.init(tool: tool, commandPrefix: inner)
        } else {
            self.init(tool: p)
        }
    }

    /// Quy tắc sinh ra khi người dùng bấm "Luôn cho phép" cho một lần gọi.
    public static func from(toolName: String, input: JSONValue) -> ToolRule {
        if toolName == "Bash", let cmd = input["command"]?.stringValue, let first = firstWord(cmd) {
            return ToolRule(tool: toolName, commandPrefix: first)
        }
        return ToolRule(tool: toolName)
    }

    public func matches(toolName: String, input: JSONValue) -> Bool {
        guard toolName == tool else { return false }
        guard let prefix = commandPrefix else { return true }
        guard let cmd = input["command"]?.stringValue else { return false }
        // Lệnh ghép không bao giờ khớp tự động: phải hỏi lại.
        let risky = [";", "&&", "||", "|", "`", "$(", ">", "<", "\n"]
        if risky.contains(where: { cmd.contains($0) }) { return false }
        return Self.firstWord(cmd) == prefix
    }

    public static func firstWord(_ cmd: String) -> String? {
        cmd.trimmingCharacters(in: .whitespacesAndNewlines)
            .split(whereSeparator: { $0 == " " || $0 == "\t" }).first.map(String.init)
    }
}
