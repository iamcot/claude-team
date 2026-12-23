import Foundation

/// One entry of the EKX knowledge graph, as `search_ekx` lists it.
public struct EKXItem: Identifiable, Equatable, Sendable {
    public var uri: String
    public var label: String
    /// Instance, Derivative Instance…
    public var type: String?
    /// "03.01.01 Business Domain"
    public var stereotype: String?
    public var source: String?
    /// Other fields the server sent, by name.
    public var extra: [String: String] = [:]

    public var id: String { uri }

    /// The stereotype without its number: "Business Domain".
    public var stereotypeName: String? {
        guard let s = stereotype else { return nil }
        let parts = s.split(separator: " ", maxSplits: 1)
        guard parts.count == 2, parts[0].allSatisfy({ $0.isNumber || $0 == "." }) else { return s }
        return String(parts[1])
    }

    /// The URI without scheme and host. Many entries share one label, so this is what tells them apart.
    public var path: String {
        guard let u = URL(string: uri), u.host != nil, u.path.count > 1 else { return uri }
        return String(u.path.dropFirst())
    }

    /// Only web addresses can be opened.
    public var webURL: URL? {
        guard let u = URL(string: uri), ["http", "https"].contains(u.scheme?.lowercased() ?? "") else { return nil }
        return u
    }
}

public struct EKXSearchPage: Equatable, Sendable {
    public var items: [EKXItem]
    /// The server's whole answer, for "Copy Raw Response".
    public var raw: String
    /// The answer could not be read as a list: show `raw` instead.
    public var unreadable: Bool
}

public enum EKXParser {
    public static func page(_ result: JSONValue) -> EKXSearchPage {
        let list = list(in: result)
        var seen = Set<String>()
        let items = (list ?? []).compactMap(item).filter { seen.insert($0.uri).inserted }
        let raw = result["structuredContent"].flatMap { $0.isNull ? nil : $0.compactString() }
            ?? MCPHTTPClient.text(of: result) ?? result.compactString()
        // A tool without output has no content at all: that is an empty list.
        let blank = (result["content"]?.arrayValue ?? []).isEmpty && result["structuredContent"]?.objectValue == nil
        return EKXSearchPage(items: items, raw: raw, unreadable: items.isEmpty && !blank && list?.isEmpty != true)
    }

    public static func item(_ v: JSONValue) -> EKXItem? {
        guard let o = v.objectValue, let uri = text(o["uri"]), !uri.isEmpty else { return nil }
        let known: Set<String> = ["uri", "label", "subject_type", "stereotype_label", "source_label"]
        var extra: [String: String] = [:]
        for (k, v) in o where !known.contains(k) { extra[k] = text(v) }
        return EKXItem(uri: uri, label: text(o["label"]) ?? uri, type: text(o["subject_type"]),
                       stereotype: text(o["stereotype_label"]), source: text(o["source_label"]), extra: extra)
    }

    /// Suggested terms: plain strings, or objects with a label.
    public static func suggestions(_ result: JSONValue, max: Int = 8) -> [String] {
        var seen = Set<String>()
        let all = (list(in: result) ?? []).compactMap { v -> String? in
            let t = v.stringValue ?? ["label", "term", "suggestion", "text", "value"].lazy.compactMap { v[$0]?.stringValue }.first
            let s = t?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return s.isEmpty || !seen.insert(s.lowercased()).inserted ? nil : s
        }
        return Array(all.prefix(max))
    }

    /// The list a tool returned. The EKX server sends `structuredContent: {"result": [...]}`; the same data as text
    /// may be one JSON document or one text block per entry.
    static func list(in result: JSONValue) -> [JSONValue]? {
        if let s = result["structuredContent"], let l = unwrap(s) { return l }
        let blocks = (result["content"]?.arrayValue ?? []).compactMap { $0["text"]?.stringValue }
        if blocks.count == 1, let v = JSONValue.parse(blocks[0]), let l = unwrap(v) { return l }
        let parsed = blocks.compactMap { JSONValue.parse($0) }.filter { $0.objectValue != nil }
        if !parsed.isEmpty { return parsed }
        return blocks.count > 1 ? blocks.map { .string($0) } : nil
    }

    private static func unwrap(_ v: JSONValue, depth: Int = 0) -> [JSONValue]? {
        if let a = v.arrayValue { return a }
        if let s = v.stringValue, depth > 0 { return JSONValue.parse(s).flatMap { $0.stringValue == nil ? unwrap($0, depth: depth + 1) : nil } }
        guard let o = v.objectValue, depth < 4 else { return nil }
        if o["uri"] != nil { return [v] }
        for k in ["result", "results", "items", "docs", "response", "suggestions", "data"] {
            if let inner = o[k], let l = unwrap(inner, depth: depth + 1) { return l }
        }
        return nil
    }

    private static func text(_ v: JSONValue?) -> String? {
        guard let v, !v.isNull else { return nil }
        if let s = v.stringValue { return s }
        if let a = v.arrayValue { return a.compactMap { text($0) }.joined(separator: ", ") }
        return v.compactString()
    }
}
