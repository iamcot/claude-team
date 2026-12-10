import Foundation

/// CLI that runs a child thread. The orchestrator is always Claude Code.
public enum ThreadEngine: String, Codable, CaseIterable, Sendable {
    case claude
    case codex

    public var displayName: String {
        switch self {
        case .claude: return "Claude Code"
        case .codex: return "Codex"
        }
    }

    /// Short name used in messages ("claude exited…", "codex exited…").
    public var binaryName: String { rawValue }

    /// Parses a tool argument or a stored value; unknown or empty → nil.
    public static func parse(_ s: String?) -> ThreadEngine? {
        guard let s = s?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !s.isEmpty else { return nil }
        switch s {
        case "claude", "claude-code", "claude_code": return .claude
        case "codex", "openai", "openai-codex": return .codex
        default: return nil
        }
    }
}

/// What `ChatSession` needs from a running engine. `SessionHost` (claude stream-json, one long-lived process) and
/// `CodexHost` (`codex app-server`, JSON-RPC, one process per thread) both translate their output into `StreamEvent`s, so the
/// chat log, costs and thread reports work the same for both.
public protocol EngineHost: AnyObject, Sendable {
    var onEvent: (@Sendable (StreamEvent) -> Void)? { get set }
    var onStateChange: (@Sendable (SessionState) -> Void)? { get set }
    var state: SessionState { get }
    var sessionId: String? { get }
    func start() throws
    func send(_ text: String) throws
    @discardableResult func interrupt() throws -> Int
    func stop(grace: TimeInterval)
}

extension SessionHost: EngineHost {}

/// Finds the `codex` binary. An app opened from Finder has no shell PATH, so look in the usual install places
/// (Homebrew, npm global prefixes, ~/.local/bin).
public enum CodexLocator {
    public static func candidates(home: String = NSHomeDirectory()) -> [String] {
        [
            "/opt/homebrew/bin/codex",
            "/usr/local/bin/codex",
            "\(home)/.local/bin/codex",
            "\(home)/.npm-global/bin/codex",
            "\(home)/.bun/bin/codex",
            "\(home)/.volta/bin/codex",
        ]
    }

    /// `setting` (path set by the user) wins when it is executable.
    public static func find(setting: String? = nil,
                            home: String = NSHomeDirectory(),
                            fileManager: FileManager = .default) -> String? {
        if let s = setting?.trimmingCharacters(in: .whitespaces), !s.isEmpty {
            let p = (s as NSString).expandingTildeInPath
            if fileManager.isExecutableFile(atPath: p) { return p }
        }
        if let p = candidates(home: home).first(where: { fileManager.isExecutableFile(atPath: $0) }) { return p }
        // nvm installs: ~/.nvm/versions/node/<version>/bin/codex (newest version first).
        let nvm = "\(home)/.nvm/versions/node"
        let versions = ((try? fileManager.contentsOfDirectory(atPath: nvm)) ?? []).sorted { $0.compare($1, options: .numeric) == .orderedDescending }
        for v in versions {
            let p = "\(nvm)/\(v)/bin/codex"
            if fileManager.isExecutableFile(atPath: p) { return p }
        }
        return nil
    }
}
