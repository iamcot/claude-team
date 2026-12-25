import Foundation

/// Tools of the wiki's MCP server (`WikiConfig`). Only the reading ones are allowed; the sandbox tools run commands and
/// write files, so they are taken out of every wiki session.
public enum WikiTools {
    static func name(_ suffix: String) -> String { WikiConfig.current.tool(suffix) }

    public static var search: String { name("kg_search") }
    static var newSession: String { name("new_session") }
    static var displayTargets: String { name("kg_display_targets") }

    public static var allowed: [String] {
        ["new_session", "kg_search", "kg_sparql", "kg_display_targets", "kg_multimodal"].map(name)
            + ["mcp__\(WikiConfig.current.name)__server_info"]
    }

    /// The names known today, and the pattern for ones added later.
    public static var blocked: [String] {
        ["sandbox_apps", "sandbox_app_skill", "sandbox_execute", "sandbox_user_decision", "sandbox_*"].map(name)
    }

    /// What the chat shows for a call; nil for tools of other servers.
    public static func label(_ tool: String) -> String? {
        guard tool.hasPrefix("mcp__") else { return nil }
        let config = WikiConfig.current
        guard config.isSet else { return nil }
        switch tool {
        case config.tool("new_session"): return "Start wiki session"
        case config.tool("kg_search"): return "Search the wiki"
        case config.tool("kg_sparql"): return "Read the wiki (SPARQL)"
        case config.tool("kg_display_targets"): return "Link sources"
        case config.tool("kg_multimodal"): return "Read wiki media"
        default: return nil
        }
    }
}
