import Foundation

/// One row of the Jira page. Built from whatever `jira_search` returns: the simplified issues of
/// mcp-atlassian (`key`, `summary`, `status: {name, category}`…) or raw Jira REST issues (`fields.*`).
public struct JiraIssue: Identifiable, Equatable, Sendable {
    public var id: String { key }
    public var key: String
    public var summary: String
    public var status: String?
    /// `done`, `indeterminate` (in progress), `new` (to do) or the category's name, lowercased.
    public var statusCategory: String?
    public var type: String?
    public var priority: String?
    public var assignee: String?
    public var updated: Date?
    public var created: Date?
    /// When it was resolved (`resolutiondate`), for the burndown.
    public var resolved: Date?
    /// Story points, filled in by the app from the configured custom field.
    public var points: Double?
    /// Assignee's avatar (`assignee.avatar_url`).
    public var avatarURL: URL?
    public var due: String?
    public var url: URL?
    /// The issue as the server sent it (shown under "Raw" in the detail view).
    public var raw: JSONValue?

    public var project: String { key.split(separator: "-").first.map(String.init) ?? key }

    public init(key: String, summary: String, status: String? = nil, statusCategory: String? = nil, type: String? = nil,
                priority: String? = nil, assignee: String? = nil, updated: Date? = nil, due: String? = nil,
                url: URL? = nil, raw: JSONValue? = nil, created: Date? = nil, resolved: Date? = nil) {
        self.key = key; self.summary = summary; self.status = status; self.statusCategory = statusCategory
        self.type = type; self.priority = priority; self.assignee = assignee; self.updated = updated; self.due = due
        self.url = url; self.raw = raw; self.created = created; self.resolved = resolved
    }
}

public struct JiraSearchResult: Equatable, Sendable {
    public var issues: [JiraIssue]
    public var total: Int?
    /// The tool's text when it could not be read as issues (shown as is).
    public var rawText: String?
}

public enum JiraIssueParser {
    /// `webBase` (e.g. `https://jira.example.com`) builds `…/browse/KEY` when an issue carries no link.
    public static func parse(toolResult: JSONValue, webBase: URL?) -> JiraSearchResult {
        var roots: [JSONValue] = []
        if let s = toolResult["structuredContent"], !s.isNull { roots.append(s) }
        let text = MCPHTTPClient.text(of: toolResult)
        if let text, let v = JSONValue.parse(text) { roots.append(v) }
        for item in toolResult["content"]?.arrayValue ?? [] {
            if let t = item["text"]?.stringValue, let v = JSONValue.parse(t) { roots.append(v) }
        }
        for root in roots {
            if let r = parse(root: root, webBase: webBase) { return r }
        }
        // Several text items, one issue each.
        let singles = roots.compactMap { issue(from: $0, webBase: webBase) }
        if !singles.isEmpty { return JiraSearchResult(issues: singles, total: nil, rawText: nil) }
        return JiraSearchResult(issues: [], total: nil, rawText: text)
    }

    static func parse(root: JSONValue, webBase: URL?) -> JiraSearchResult? {
        let list: [JSONValue]?
        if let a = root.arrayValue { list = a }
        else if let a = root["issues"]?.arrayValue { list = a }
        else if let a = root["result"]?["issues"]?.arrayValue { list = a }
        else if let a = root["data"]?["issues"]?.arrayValue { list = a }
        else { list = nil }
        guard let list else { return nil }
        let issues = list.compactMap { issue(from: $0, webBase: webBase) }
        if issues.isEmpty && !list.isEmpty { return nil }
        let total = root["total"]?.intValue ?? root["result"]?["total"]?.intValue
        return JiraSearchResult(issues: issues, total: total, rawText: nil)
    }

    static func issue(from v: JSONValue, webBase: URL?) -> JiraIssue? {
        guard let key = v["key"]?.stringValue ?? v["issue_key"]?.stringValue else { return nil }
        func pick(_ names: String...) -> JSONValue? { field(v, names) }
        let statusV = pick("status")
        var category = statusV?["category"]?.stringValue
            ?? statusV?["statusCategory"]?["key"]?.stringValue
            ?? statusV?["statusCategory"]?["name"]?.stringValue
            ?? statusV?["status_category"]?.stringValue
        category = category?.lowercased()
        var url = (pick("url", "browse_url", "link")?.stringValue).flatMap { URL(string: $0) }
        if url == nil, let selfLink = v["self"]?.stringValue, let r = selfLink.range(of: "/rest/api/") {
            url = URL(string: String(selfLink[..<r.lowerBound]) + "/browse/" + key)
        }
        if url == nil, let webBase { url = webBase.appendingPathComponent("browse").appendingPathComponent(key) }
        let assigneeV = pick("assignee")
        let avatar = (assigneeV?["avatar_url"]?.stringValue ?? assigneeV?["avatarUrls"]?["48x48"]?.stringValue)
            .flatMap { URL(string: $0) }
        var issue = JiraIssue(key: key,
                         summary: name(pick("summary", "title")) ?? "",
                         status: name(statusV),
                         statusCategory: category,
                         type: name(pick("issue_type", "issuetype", "type")),
                         priority: name(pick("priority")),
                         assignee: person(pick("assignee")),
                         updated: pick("updated", "updated_at").flatMap { $0.stringValue }.flatMap(parseDate),
                         due: name(pick("duedate", "due_date")),
                         url: url,
                         raw: v,
                         created: pick("created", "created_at").flatMap { $0.stringValue }.flatMap(parseDate),
                         resolved: pick("resolutiondate", "resolution_date").flatMap { $0.stringValue }.flatMap(parseDate))
        issue.avatarURL = avatar
        return issue
    }

    /// Number in a custom field: `{"customfield_X": {"value": 5}}` (mcp-atlassian), `fields.customfield_X: 5`
    /// (REST) or a numeric string.
    public static func number(in v: JSONValue?, field: String) -> Double? {
        guard let v, !field.isEmpty, let x = self.field(v, [field]) else { return nil }
        let inner = x["value"] ?? x
        return inner.doubleValue ?? inner.stringValue.flatMap { Double($0) }
    }

    /// First non-null value among `names`, at the top level or under `fields`.
    static func field(_ v: JSONValue, _ names: [String]) -> JSONValue? {
        for n in names {
            if let x = v[n], !x.isNull { return x }
            if let x = v["fields"]?[n], !x.isNull { return x }
        }
        return nil
    }

    static func name(_ x: JSONValue?) -> String? {
        guard let x else { return nil }
        return x.stringValue ?? x["name"]?.stringValue ?? x["value"]?.stringValue ?? x["display_name"]?.stringValue
    }

    /// A person's name; nil for none (mcp-atlassian sends `{"display_name": "Unassigned"}`).
    static func person(_ x: JSONValue?) -> String? {
        guard let x else { return nil }
        let n = x.stringValue ?? x["display_name"]?.stringValue ?? x["displayName"]?.stringValue
            ?? x["name"]?.stringValue ?? x["email"]?.stringValue
        guard let n, !n.isEmpty, n != "Unassigned" else { return nil }
        return n
    }

    /// Jira dates: `2026-12-10T07:30:04.000+0000`, ISO 8601 with colon, mcp-atlassian's
    /// `2026-12-10 07:30:04 UTC` (zone abbreviation of the server; read as UTC when unknown), or a plain date.
    public static func parseDate(_ s: String) -> Date? {
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = iso.date(from: s) { return d }
        iso.formatOptions = [.withInternetDateTime]
        if let d = iso.date(from: s) { return d }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        for fmt in ["yyyy-MM-dd'T'HH:mm:ss.SSSZ", "yyyy-MM-dd'T'HH:mm:ssZ", "yyyy-MM-dd HH:mm:ss zzz", "yyyy-MM-dd HH:mm:ss"] {
            f.dateFormat = fmt
            if let d = f.date(from: s) { return d }
        }
        f.timeZone = TimeZone(identifier: "UTC")
        if s.count > 19, let d = { f.dateFormat = "yyyy-MM-dd HH:mm:ss"; return f.date(from: String(s.prefix(19))) }() {
            return d
        }
        f.dateFormat = "yyyy-MM-dd"
        f.timeZone = .current
        return f.date(from: String(s.prefix(10)))
    }
}
