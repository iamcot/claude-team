import Foundation

public struct JiraBoard: Identifiable, Equatable, Codable, Sendable {
    public var id: String
    public var name: String
    public var type: String?
    public init(id: String, name: String, type: String? = nil) { self.id = id; self.name = name; self.type = type }
}

public struct JiraSprint: Identifiable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var state: String?
    public var start: Date?
    public var end: Date?
    public var goal: String?
}

public struct JiraComment: Identifiable, Equatable, Sendable {
    public var id: String
    public var author: String?
    public var created: Date?
    public var body: String
    /// Jira's HTML of the comment (`expand=renderedFields`), when the server sends it.
    public var html: String?
}

/// `jira_get_issue` result: the list fields plus text, people, comments and related issues.
public struct JiraIssueDetail: Equatable, Sendable {
    public var issue: JiraIssue
    public var description: String?
    /// Jira's HTML of the description (`rendered_fields.description`).
    public var descriptionHTML: String?
    public var reporter: String?
    public var created: Date?
    public var labels: [String]
    public var components: [String]
    public var comments: [JiraComment]
    /// Subtasks and linked issues, with how they relate ("Subtask", "blocks", "is blocked by"…).
    public var related: [(relation: String, issue: JiraIssue)]
    public var raw: JSONValue

    public static func == (a: JiraIssueDetail, b: JiraIssueDetail) -> Bool {
        a.issue == b.issue && a.raw == b.raw
    }
}

/// Reads boards, sprints and issue details from the Jira MCP server's JSON (mcp-atlassian shapes,
/// raw Jira REST shapes, snake_case or camelCase).
public enum JiraAgileParser {
    /// First array found: the value itself or under one of `keys`.
    static func list(_ v: JSONValue?, _ keys: [String]) -> [JSONValue] {
        guard let v else { return [] }
        if let a = v.arrayValue { return a }
        for k in keys { if let a = v[k]?.arrayValue { return a } }
        return []
    }

    static func idString(_ v: JSONValue?) -> String? {
        guard let v else { return nil }
        if let s = v.stringValue { return s }
        if let n = v.doubleValue { return String(Int(n)) }
        return nil
    }

    public static func boards(_ v: JSONValue?) -> [JiraBoard] {
        list(v, ["boards", "values", "results"]).compactMap { (b: JSONValue) -> JiraBoard? in
            guard let id = idString(b["id"]), let name = b["name"]?.stringValue else { return nil }
            return JiraBoard(id: id, name: name, type: b["type"]?.stringValue)
        }
    }

    public static func sprints(_ v: JSONValue?) -> [JiraSprint] {
        list(v, ["sprints", "values", "results"]).compactMap { (s: JSONValue) -> JiraSprint? in
            guard let id = idString(s["id"]), let name = s["name"]?.stringValue else { return nil }
            func date(_ keys: String...) -> Date? {
                for k in keys { if let d = s[k]?.stringValue.flatMap(JiraIssueParser.parseDate) { return d } }
                return nil
            }
            return JiraSprint(id: id, name: name, state: s["state"]?.stringValue?.lowercased(),
                              start: date("start_date", "startDate"), end: date("end_date", "endDate"),
                              goal: s["goal"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 })
        }
    }

    public static func detail(_ v: JSONValue, webBase: URL?) -> JiraIssueDetail? {
        let root = v["issue"] ?? v
        guard let issue = JiraIssueParser.issue(from: root, webBase: webBase) else { return nil }
        func pick(_ names: String...) -> JSONValue? { JiraIssueParser.field(root, names) }
        func strings(_ x: JSONValue?) -> [String] {
            (x?.arrayValue ?? []).compactMap { JiraIssueParser.name($0) }
        }
        let rendered = v["rendered_fields"] ?? v["renderedFields"] ?? root["rendered_fields"] ?? root["renderedFields"]
        var commentHTML: [String: String] = [:]
        for c in list(rendered?["comment"], ["comments"]) {
            if let id = idString(c["id"]), let b = c["body"]?.stringValue { commentHTML[id] = b }
        }
        let comments: [JiraComment] = list(pick("comments", "comment"), ["comments"]).enumerated().map { i, c in
            let id = idString(c["id"]) ?? String(i)
            return JiraComment(id: id,
                               author: JiraIssueParser.person(c["author"]),
                               created: c["created"]?.stringValue.flatMap(JiraIssueParser.parseDate),
                               body: text(c["body"]) ?? "",
                               html: commentHTML[id])
        }
        var related: [(relation: String, issue: JiraIssue)] = []
        for s in list(pick("subtasks"), []) {
            if let i = JiraIssueParser.issue(from: s, webBase: webBase) { related.append(("Subtask", i)) }
        }
        for l in list(pick("issuelinks", "issue_links", "links"), []) {
            let type = l["type"]
            if let o = l["outward_issue"] ?? l["outwardIssue"], let i = JiraIssueParser.issue(from: o, webBase: webBase) {
                related.append((type?["outward"]?.stringValue ?? JiraIssueParser.name(type) ?? "relates to", i))
            }
            if let o = l["inward_issue"] ?? l["inwardIssue"], let i = JiraIssueParser.issue(from: o, webBase: webBase) {
                related.append((type?["inward"]?.stringValue ?? JiraIssueParser.name(type) ?? "relates to", i))
            }
        }
        if let parent = pick("parent"), let i = JiraIssueParser.issue(from: parent, webBase: webBase) {
            related.insert(("Parent", i), at: 0)
        }
        return JiraIssueDetail(issue: issue,
                               description: text(pick("description")),
                               descriptionHTML: rendered?["description"]?.stringValue,
                               reporter: JiraIssueParser.person(pick("reporter")),
                               created: pick("created")?.stringValue.flatMap(JiraIssueParser.parseDate),
                               labels: strings(pick("labels")),
                               components: strings(pick("components")),
                               comments: comments,
                               related: related,
                               raw: v)
    }

    /// Plain text of a Jira text field: a string, or an Atlassian Document Format tree (its text nodes).
    static func text(_ x: JSONValue?) -> String? {
        guard let x else { return nil }
        if let s = x.stringValue { return s.isEmpty ? nil : s }
        var out = ""
        func walk(_ n: JSONValue) {
            if let t = n["text"]?.stringValue { out += t }
            for c in n["content"]?.arrayValue ?? [] { walk(c) }
            if ["paragraph", "heading", "listItem", "codeBlock"].contains(n["type"]?.stringValue ?? "") { out += "\n" }
        }
        walk(x)
        let t = out.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? nil : t
    }
}
