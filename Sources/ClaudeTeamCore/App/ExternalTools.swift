import Foundation

/// Opening a thread outside the app: Terminal (claude --resume) and VS Code. Pure helpers, tested in Core.
public enum ExternalTools {
    /// POSIX shell single-quoting: `it's` → `'it'\''s'`.
    public static func shellQuote(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// AppleScript string literal (backslash and double quote escaped).
    public static func appleScriptString(_ s: String) -> String {
        "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    /// Shell command run in Terminal: go to the thread's folder and resume its claude session.
    public static func resumeCommand(cwd: String, claudePath: String, sessionId: String) -> String {
        "cd \(shellQuote(cwd)) && \(shellQuote(claudePath)) --resume \(shellQuote(sessionId))"
    }

    /// Same for a Codex thread: the interactive `codex resume <id>`.
    public static func codexResumeCommand(cwd: String, codexPath: String, sessionId: String) -> String {
        "cd \(shellQuote(cwd)) && \(shellQuote(codexPath)) resume \(shellQuote(sessionId))"
    }

    /// AppleScript that opens a new Terminal window running `command`.
    public static func terminalScript(command: String) -> String {
        """
        tell application "Terminal"
            activate
            do script \(appleScriptString(command))
        end tell
        """
    }

    public static let vsCodeCandidates = [
        "/usr/local/bin/code",
        "/opt/homebrew/bin/code",
        "/Applications/Visual Studio Code.app/Contents/Resources/app/bin/code",
    ]

    /// The `code` CLI if installed (first executable candidate), else nil (the app falls back to a vscode:// URL).
    public static func vsCodeCLI(isExecutable: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }) -> String? {
        vsCodeCandidates.first(where: isExecutable)
    }

    /// `vscode://file/<path>` with the path percent-encoded.
    public static func vsCodeURL(path: String) -> URL? {
        let encoded = path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? path
        return URL(string: "vscode://file" + (encoded.hasPrefix("/") ? encoded : "/" + encoded))
    }
}
