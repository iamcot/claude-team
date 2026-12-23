import Foundation

/// `/ekx …` and `/wiki …` typed in a chat box. The app turns them into a request itself, so they work the same for the
/// orchestrator, Claude threads and Codex threads (and `claude` does not see an unknown slash command).
public enum EKXSkill {
    public static let commands = ["/ekx", "/wiki"]
    public static let summary = "Look something up in the company wiki (SAP EKX)"

    /// What follows the command; nil when `text` is not one. Empty = only open the EKX window.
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

    private static let lead = "Look this up in the company wiki (SAP EKX knowledge graph): "
    private static let marker = "\n\n[app instructions] "

    /// What the user typed, for a message read back from the transcript; other text stays as it is.
    public static func display(_ text: String) -> String {
        guard text.hasPrefix(lead), let r = text.range(of: marker, options: .backwards) else { return text }
        return "/ekx " + text[text.index(text.startIndex, offsetBy: lead.count)..<r.lowerBound]
    }

    public static func prompt(_ query: String) -> String {
        lead + query + marker + """
        Call the app's ekx_read tool yourself (no thread needed) with tool search_ekx, arguments \
        {"query": the key words, "hits": 10} and show=true, which also opens the results in the app's EKX window. If the \
        request is a question, search its key terms; EKX labels are mostly English, so translate them, and try another \
        term when nothing fits. Reply with a short answer in the user's language, then a table of the best matches (at \
        most 5): #, Label, Stereotype, Source, URI. Say only what the results show; an entry's label alone is not an \
        explanation of the subject.
        """
    }
}
