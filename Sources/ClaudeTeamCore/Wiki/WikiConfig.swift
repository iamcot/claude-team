import Foundation

/// Which wiki the app talks to. Nothing about it is built in: the user types it in Settings ▸ Wiki.
public struct WikiConfig: Equatable, Sendable {
    public static let nameKey = "claudeteam.wikiServerName"
    public static let urlKey = "claudeteam.wikiServerURL"

    /// Name of the MCP server in the user's Claude Code. Its tools start with the same name (`<name>_kg_search`), and
    /// so do the settings and the folder of the wiki's conversations. Empty = no wiki.
    public var name: String
    /// Address of the MCP server; only needed to add it to Claude Code, and for links to its web site.
    public var url: String

    public init(name: String, url: String = "") {
        self.name = Self.clean(name)
        self.url = url.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static var current: WikiConfig {
        let d = UserDefaults.standard
        return WikiConfig(name: d.string(forKey: nameKey) ?? "", url: d.string(forKey: urlKey) ?? "")
    }

    public func save() {
        UserDefaults.standard.set(name, forKey: Self.nameKey)
        UserDefaults.standard.set(url, forKey: Self.urlKey)
    }

    public var isSet: Bool { !name.isEmpty }

    /// Web site of the wiki: the MCP host without a leading `mcp.`.
    public var siteHost: String? {
        guard let host = URL(string: url)?.host, !host.isEmpty else { return nil }
        return host.hasPrefix("mcp.") ? String(host.dropFirst(4)) : host
    }

    /// Full name of a server tool as Claude Code calls it: `kg_search` → `mcp__<name>__<name>_kg_search`.
    func tool(_ suffix: String) -> String { "mcp__\(name)__\(shortTool(suffix))" }

    /// The name the server itself uses: `kg_search` → `<name>_kg_search`.
    func shortTool(_ suffix: String) -> String { "\(name)_\(suffix)" }

    /// Only what Claude Code accepts in a server name. It is also a folder name and a command argument.
    static func clean(_ s: String) -> String {
        let ok = s.filter { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
        return String(ok.drop { $0 == "-" })
    }
}
