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

    /// Lần gọi này có được cho qua không cần hỏi: Bash tách theo lệnh con (`ShellCommand`), mỗi lệnh con phải chỉ đọc
    /// hoặc khớp một quy tắc; lệnh không kiểm được (`$(`, ghi file…) thì luôn hỏi. Tool khác: khớp một quy tắc.
    public static func allows(_ rules: [ToolRule], toolName: String, input: JSONValue) -> Bool {
        guard toolName == "Bash" else { return rules.contains { $0.matches(toolName: toolName, input: input) } }
        if rules.contains(where: { $0.tool == "Bash" && $0.commandPrefix == nil }) { return true }
        guard let cmd = input["command"]?.stringValue, let segments = ShellCommand.split(cmd) else { return false }
        let prefixes = Set(rules.filter { $0.tool == "Bash" }.compactMap(\.commandPrefix))
        return segments.allSatisfy { ShellCommand.isReadOnly($0) || prefixes.contains($0[0]) }
    }

    /// Quy tắc lưu khi bấm "Luôn cho phép": Bash thì một quy tắc cho mỗi lệnh con chưa chỉ đọc (`cd x; npm test`
    /// → `Bash(npm)`); lệnh không tách được thì theo từ đầu như cũ (lần sau vẫn hỏi).
    public static func rules(toolName: String, input: JSONValue) -> [ToolRule] {
        if toolName == "Bash", let cmd = input["command"]?.stringValue, let segments = ShellCommand.split(cmd) {
            var seen: [String] = []
            for s in segments where !ShellCommand.isReadOnly(s) && !seen.contains(s[0]) { seen.append(s[0]) }
            if !seen.isEmpty { return seen.map { ToolRule(tool: toolName, commandPrefix: $0) } }
        }
        return [from(toolName: toolName, input: input)]
    }

    /// Nhãn trên nút cho nhiều quy tắc: `Bash(git, npm …)`.
    public static func label(_ rules: [ToolRule]) -> String {
        guard let first = rules.first else { return "" }
        let prefixes = rules.compactMap(\.commandPrefix)
        guard rules.count > 1, prefixes.count == rules.count, rules.allSatisfy({ $0.tool == first.tool }) else {
            return rules.map(\.label).joined(separator: ", ")
        }
        return "\(first.tool)(\(prefixes.joined(separator: ", ")) …)"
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
