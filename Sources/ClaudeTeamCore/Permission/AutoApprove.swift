import Foundation

/// Project setting "allow without asking" (on by default, user decision 2026-12-09: too many approval cards):
/// every tool call is allowed except a short list of risky shell commands and file edits outside the project folder,
/// which still get a card. The role policy (orchestrator / research threads never edit) is checked before this.
public enum AutoApprove {
    /// Patterns that always need the user (checked on the whole command, so `$(…)`, pipes and heredocs are covered).
    static let risky: [NSRegularExpression] = [
        #"(^|[^\w-])(sudo|su|doas)\s"#,
        #"(^|[^\w-])rm\s+(-[^\s]*[rRf]|--recursive|--force)"#,
        #"(^|[^\w-])git\s+(-C\s+\S+\s+)?(push|commit|reset|clean|rebase|restore|revert|merge|filter-branch|filter-repo)\b"#,
        #"(^|[^\w-])git\s+(-C\s+\S+\s+)?(checkout|switch)\b"#,
        #"(^|[^\w-])git\s+(-C\s+\S+\s+)?branch\s+-[dDmM]"#,
        #"(^|[^\w-])git\s+(-C\s+\S+\s+)?stash\s+(drop|clear|pop)"#,
        #"(^|[^\w-])(chmod|chown|chgrp|kill|killall|pkill|shutdown|reboot|halt|launchctl|diskutil|mkfs\S*|dd|crontab)\s"#,
        #"\|\s*(sudo\s+)?(sh|bash|zsh|fish)\b"#,
        #"(^|[^\w-])(npm|pnpm|yarn)\s+publish\b"#,
        #"(^|[^\w-])(docker|podman)\s+(push|rm|rmi|system\s+prune)\b"#,
        #"(^|[^\w-])(cf|kubectl|helm|terraform)\s+(delete|destroy|apply|push|uninstall|scale)\b"#,
    ].map { try! NSRegularExpression(pattern: $0) }

    public static func isRisky(_ command: String) -> Bool {
        let r = NSRange(command.startIndex..., in: command)
        return risky.contains { $0.firstMatch(in: command, range: r) != nil }
    }

    /// Whether the call goes through without a card. `folder`: the project folder (thread worktrees are inside it), including the folders linked into it.
    public static func allows(toolName: String, input: JSONValue, folder: String?) -> Bool {
        if toolName == "Bash" {
            guard let cmd = input["command"]?.stringValue else { return false }
            return !isRisky(cmd)
        }
        if ["Edit", "Write", "MultiEdit", "NotebookEdit"].contains(toolName) {
            guard let folder, let path = input["file_path"]?.stringValue ?? input["notebook_path"]?.stringValue else { return false }
            let root = URL(fileURLWithPath: folder).standardizedFileURL.path
            let file = URL(fileURLWithPath: path).standardizedFileURL.path
            func inside(_ dir: String) -> Bool { file == dir || file.hasPrefix(dir.hasSuffix("/") ? dir : dir + "/") }
            // Folders the user linked into the project count as part of it, also by their real path.
            return inside(root) || FolderLinks.list(in: root).contains { inside($0.target) }
        }
        return true
    }
}
