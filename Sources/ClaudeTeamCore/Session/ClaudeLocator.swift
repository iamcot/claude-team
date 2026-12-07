import Foundation

/// Dò binary `claude`. App mở từ Finder không có PATH của shell nên dò theo đường dẫn cố định.
public enum ClaudeLocator {
    public static func candidates(home: String = NSHomeDirectory()) -> [String] {
        [
            "\(home)/.local/bin/claude",
            "\(home)/.claude/local/claude",
            "/opt/homebrew/bin/claude",
            "/usr/local/bin/claude",
        ]
    }

    /// `setting` (đường dẫn người dùng đặt) thắng nếu chạy được.
    public static func find(setting: String? = nil,
                            home: String = NSHomeDirectory(),
                            fileManager: FileManager = .default) -> String? {
        if let s = setting?.trimmingCharacters(in: .whitespaces), !s.isEmpty {
            let p = (s as NSString).expandingTildeInPath
            if fileManager.isExecutableFile(atPath: p) { return p }
        }
        return candidates(home: home).first { fileManager.isExecutableFile(atPath: $0) }
    }
}
