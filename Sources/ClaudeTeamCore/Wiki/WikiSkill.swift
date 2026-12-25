import Foundation

/// `/wiki …` (or `/<name of the wiki server> …`) typed in a chat box. The app turns them into a request itself, so they work the same for the
/// orchestrator, Claude threads and Codex threads (and `claude` does not see an unknown slash command).
public enum WikiSkill {
    public static var commands: [String] {
        let name = WikiConfig.current.name.lowercased()
        return name.isEmpty || name == "wiki" ? ["/wiki"] : ["/\(name)", "/wiki"]
    }
    public static let summary = "Look something up in the company wiki"

    /// What follows the command; nil when `text` is not one. Empty = only open the wiki window.
    public static func query(in text: String) -> String? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let c = commands.first(where: { t.lowercased().hasPrefix($0) }) else { return nil }
        let rest = t.dropFirst(c.count)
        guard rest.first?.isWhitespace ?? true else { return nil }
        return rest.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Commands to offer while the user types the first word.
    public static func matches(_ draft: String) -> [String] {
        guard draft.hasPrefix("/"), !draft.contains(where: \.isWhitespace) else { return [] }
        return commands.filter { $0.hasPrefix(draft.lowercased()) }
    }

    private static let lead = "Look this up in the company wiki: "
    private static let marker = "\n\n[app instructions] "

    /// What the user typed, for a message read back from the transcript; other text stays as it is.
    public static func display(_ text: String) -> String {
        // Earlier versions wrote the wiki's name in brackets before the colon.
        guard let l = text.range(of: "^Look this up in the company wiki( \\([^)\n]*\\))?: ", options: .regularExpression),
              let r = text.range(of: marker, options: .backwards), l.upperBound <= r.lowerBound else { return text }
        return "/wiki " + text[l.upperBound..<r.lowerBound]
    }

    public static func prompt(_ query: String) -> String {
        lead + query + marker + """
        Call the app's wiki_read tool yourself (no thread needed) with this as the question and show=true, which also \
        opens the answer in the app's wiki window. Then give the answer in short, in the user's language, and keep its \
        source links. Say only what it returned.
        """
    }
}
