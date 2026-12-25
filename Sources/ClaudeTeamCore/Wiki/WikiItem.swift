import Foundation

/// One entry of the wiki, as its `kg_search` lists it.
public struct WikiItem: Identifiable, Equatable, Sendable {
    public var uri: String
    public var label: String
    /// "6X1"
    public var identifier: String?
    /// "Scope Item"
    public var type: String?
    /// "04.02.03 Solution Process"
    public var stereotype: String?
    public var source: String?
    public var domain: String?
    /// Page of the entry on the wiki's site, when the server gave it (`kg_display_targets`).
    public var page: URL?
    /// Other fields the server sent, by name.
    public var extra: [String: String] = [:]

    public var id: String { uri }

    /// The URI without scheme and host. Many entries share one label, so this is what tells them apart.
    public var path: String {
        guard let u = URL(string: uri), u.host != nil, u.path.count > 1 else { return uri }
        return String(u.path.dropFirst())
    }

    /// The entry on the wiki's site.
    public var webURL: URL? { page ?? Self.pageURL(uri) }

    static func pageURL(_ uri: String) -> URL? {
        var ok = CharacterSet.alphanumerics
        ok.insert(charactersIn: "-._~")
        guard !uri.isEmpty, let host = WikiConfig.current.siteHost, let e = uri.addingPercentEncoding(withAllowedCharacters: ok) else { return nil }
        return URL(string: "https://\(host)/tools/search/detail?uri=" + e)
    }
}

public struct WikiSearchPage: Equatable, Sendable {
    public var items: [WikiItem]
    /// Entries the server sent, before double ones were dropped (the next offset).
    public var received: Int
    /// The server's whole answer, for "Copy Raw Response".
    public var raw: String
    /// The answer could not be read as a list: show `raw` instead.
    public var unreadable: Bool
}

/// Reads tool results of the wiki server: `{"schema_version":1,"ok":true,"data":{…}}` as text.
public enum WikiParser {
    /// `data` of the answer. Throws the server's message when `ok` is false; nil when it is not such an answer.
    static func data(_ text: String) throws -> JSONValue? {
        guard var v = object(text) else { return nil }
        // Claude Code may pass on structured content: the same text inside {"result": "…"}.
        if v["ok"] == nil, let inner = v["result"]?.stringValue, let o = object(inner) { v = o }
        if v["ok"]?.boolValue == false {
            let e = v["error"]
            throw WikiError.server(e?["message"]?.stringValue ?? e?.stringValue ?? v["message"]?.stringValue ?? "The wiki returned an error.")
        }
        return v["ok"]?.boolValue == true ? v["data"] : nil
    }

    /// The JSON object in `text`: all of it, or the part after the resource links of `kg_display_targets`.
    private static func object(_ text: String) -> JSONValue? {
        if let v = JSONValue.parse(text), v.objectValue != nil { return v }
        var from = text.startIndex
        while let r = text.range(of: "\n{", range: from..<text.endIndex) {
            if let v = JSONValue.parse(String(text[text.index(after: r.lowerBound)...])), v.objectValue != nil { return v }
            from = r.upperBound
        }
        return nil
    }

    public static func page(_ text: String) throws -> WikiSearchPage {
        let hits = try data(text)?["hits"]?.arrayValue
        var seen = Set<String>()
        let items = (hits ?? []).compactMap(item).filter { seen.insert($0.uri).inserted }
        return WikiSearchPage(items: items, received: hits?.count ?? 0, raw: text, unreadable: hits == nil)
    }

    public static func item(_ v: JSONValue) -> WikiItem? {
        guard let o = v.objectValue, let uri = o["uri"]?.stringValue, !uri.isEmpty else { return nil }
        let known: Set<String> = ["uri", "label", "identifier", "type_label", "stereotype_label", "source_label", "domain_label"]
        var extra: [String: String] = [:]
        for (k, v) in o where !known.contains(k) { extra[k] = text(v) }
        return WikiItem(uri: uri, label: text(o["label"]) ?? text(o["unique_name"]) ?? uri, identifier: text(o["identifier"]),
                       type: text(o["type_label"]), stereotype: text(o["stereotype_label"]), source: text(o["source_label"]),
                       domain: text(o["domain_label"]), extra: extra)
    }

    /// Entry pages by URI, from `kg_display_targets`. Web addresses only.
    static func pages(_ text: String) -> [(uri: String, page: URL)] {
        let links = (try? data(text))?["entity_links"]?.arrayValue ?? []
        return links.compactMap { l in
            guard let uri = l["subjecturi"]?.stringValue, let s = l["url"]?.stringValue, let url = URL(string: s),
                  url.scheme?.lowercased() == "https" else { return nil }
            return (uri, url)
        }
    }

    private static func text(_ v: JSONValue?) -> String? {
        guard let v, !v.isNull else { return nil }
        let s: String
        if let str = v.stringValue { s = withoutHTML(str) }
        else if let a = v.arrayValue { s = a.compactMap { text($0) }.joined(separator: ", ") }
        else { s = v.compactString() }
        return s.isEmpty ? nil : s
    }

    /// Wiki texts may hold HTML: only the words are shown, never the markup.
    static func withoutHTML(_ s: String) -> String {
        guard s.contains("<") || s.contains("&") else { return s }
        var t = s.replacingOccurrences(of: "(?is)<(script|style)\\b.*?</\\1\\s*>", with: "", options: .regularExpression)
            .replacingOccurrences(of: "(?i)<(li|br|p|div|tr)\\b[^>]*>", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "</?[A-Za-z!][^>]*>", with: "", options: .regularExpression)
        for (a, b) in [("&nbsp;", " "), ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"), ("&amp;", "&")] {
            t = t.replacingOccurrences(of: a, with: b)
        }
        return t.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}

/// The wiki entries behind the latest answer of a conversation, read from its events (or its transcript lines).
public struct WikiSources: Equatable, Sendable {
    private var hits: [WikiItem] = []
    private var pages: [String: URL] = [:]
    private var linked: [String] = []
    private var tools: [String: String] = [:]

    public init() {}

    public init(transcript: Data) {
        for line in String(decoding: transcript, as: UTF8.self).split(separator: "\n") {
            if let ev = StreamEvent.parse(line: String(line)) { apply(ev) }
        }
    }

    /// The entries Claude linked, in its order; without links, the first search hits.
    public var items: [WikiItem] {
        guard !linked.isEmpty else { return Array(hits.prefix(12)) }
        return linked.map { uri in
            var i = hits.first { $0.uri == uri } ?? WikiItem(uri: uri, label: uri)
            i.page = pages[uri]
            return i
        }
    }

    public mutating func apply(_ ev: StreamEvent) {
        switch ev {
        case .assistant(let m):
            for case .toolUse(let id, let name, _) in m.content { tools[id] = name }
        case .user(let m):
            // A new question: its answer has its own sources.
            if m.content.contains(where: { if case .text = $0 { return true } else { return false } }) { self = WikiSources() }
            for case .toolResult(let id, let text, false) in m.content {
                if tools[id] == WikiTools.search {
                    let known = Set(hits.map(\.uri))
                    hits += ((try? WikiParser.page(text))?.items ?? []).filter { !known.contains($0.uri) }
                } else if tools[id] == WikiTools.displayTargets {
                    for p in WikiParser.pages(text) where pages.updateValue(p.page, forKey: p.uri) == nil { linked.append(p.uri) }
                }
            }
        default: break
        }
    }
}
