import Foundation

/// Tools of the `ekx` MCP server. Only the reading ones are allowed; the sandbox tools run commands and write files,
/// so they are taken out of every EKX session.
public enum EKXTools {
    static let prefix = "mcp__\(EKXCLI.serverName)__"
    public static let search = prefix + "ekx_kg_search"
    static let newSession = prefix + "ekx_new_session"
    static let displayTargets = prefix + "ekx_kg_display_targets"

    public static let allowed = ["ekx_new_session", "ekx_kg_search", "ekx_kg_sparql", "ekx_kg_display_targets",
                                 "ekx_kg_multimodal", "server_info"].map { prefix + $0 }

    /// The names known today, and the pattern for ones added later.
    public static let blocked = ["ekx_sandbox_apps", "ekx_sandbox_app_skill", "ekx_sandbox_execute",
                                 "ekx_sandbox_user_decision", "ekx_sandbox_*"].map { prefix + $0 }

    /// What the chat shows for a call; nil for tools of other servers.
    public static func label(_ name: String) -> String? {
        guard name.hasPrefix(prefix) else { return nil }
        switch String(name.dropFirst(prefix.count)) {
        case "ekx_new_session": return "Start EKX session"
        case "ekx_kg_search": return "Search EKX"
        case "ekx_kg_sparql": return "Read EKX (SPARQL)"
        case "ekx_kg_display_targets": return "Link sources"
        case "ekx_kg_multimodal": return "Read EKX media"
        default: return nil
        }
    }
}
