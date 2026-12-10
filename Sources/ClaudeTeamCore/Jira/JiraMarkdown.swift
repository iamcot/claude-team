import Foundation

/// Cleans the Markdown that the Jira MCP server makes from Jira's wiki markup before it is rendered:
/// escaped punctuation (`\*\*Background:\*\*`), `{*}` bold markers, wiki bullets (`*`, `**`, `****`),
/// and empty bold markers left from table cells (`** | ** ****`).
public enum JiraMarkdown {
    public static func clean(_ s: String) -> String {
        var t = s.replacingOccurrences(of: "\r\n", with: "\n")
        // Backslash escapes: \* \_ \[ … → the character.
        t = t.replacingOccurrences(of: #"\\([\\`*_{}\[\]()#+\-.!|~>])"#, with: "$1", options: .regularExpression)
        // {*}bold{*} (wiki inline marker, after escaping it reads {**}).
        t = t.replacingOccurrences(of: #"\{\*{1,2}\}"#, with: "**", options: .regularExpression)
        let lines = t.components(separatedBy: "\n").map { line -> String in
            var l = line
            // Wiki bullets: "* a", "** b", "**** c" → "- a", "  - b".
            if let r = l.range(of: #"^\s*\*+\s+(?=\S)"#, options: .regularExpression) {
                let stars = l[r].filter { $0 == "*" }.count
                let depth = stars > 2 ? stars / 2 : stars
                l = String(repeating: "  ", count: max(0, depth - 1)) + "- " + l[r.upperBound...]
            }
            // Bold markers with nothing inside: "** **", "****", a lone "**".
            l = l.replacingOccurrences(of: #"\*\*\s*\*\*"#, with: "", options: .regularExpression)
            l = l.replacingOccurrences(of: #"(^|\s)\*\*(?=\s|\||$)"#, with: "$1", options: .regularExpression)
            return l
        }
        return lines.joined(separator: "\n")
    }
}
