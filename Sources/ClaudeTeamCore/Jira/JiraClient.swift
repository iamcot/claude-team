import Foundation

public enum JiraError: Error, LocalizedError, Equatable {
    case notSignedIn
    case noServer
    case noTool(String)
    case notReadTool(String)
    case notWriteTool(String)

    public var errorDescription: String? {
        switch self {
        case .notSignedIn: return "Sign in to Jira to see your issues."
        case .noServer: return "Enter your company's Jira MCP server in Settings ▸ Jira first."
        case .noTool(let t): return "The Jira server has no \(t) tool."
        case .notReadTool(let t): return "\(t) is not a read tool: call it with jira_write."
        case .notWriteTool(let t): return "\(t) cannot be called with jira_write (reads go through jira_read; deletes are done by the user in Jira)."
        }
    }
}

/// The company Jira MCP server, used read-only: sign in (OAuth + DCR + PKCE, loopback redirect),
/// keep and refresh the token, search issues with `jira_search`. The tab only reads; threads may write through
/// `jira_write` (no deletes).
public actor JiraClient {
    /// Stands in until the user enters a server in Settings ▸ Jira; `.invalid` never resolves.
    private static let noServer = URL(string: "https://jira.invalid/mcp")!
    public static let serverKey = "claudeteam.jiraServerURL"

    public let serverURL: URL
    private let file: OAuthStateFile
    private let oauth: OAuthClient
    private let mcp: MCPHTTPClient
    private var state: OAuthState?
    /// Input-schema properties per tool (read once per sign-in).
    private var schemas: [String: [String: JSONValue]]?
    /// The server's tool definitions (name, description, inputSchema, annotations), read with `schemas`.
    private var toolDefs: [JSONValue] = []
    private var avatarCache: [URL: Data] = [:]
    private var avatarLogged = false

    public init(serverURL: URL? = JiraClient.configuredServer(), file: OAuthStateFile = OAuthStateFile(),
                session: URLSession = .shared) {
        let serverURL = serverURL ?? Self.noServer
        self.serverURL = serverURL
        self.file = file
        oauth = OAuthClient(session: session)
        mcp = MCPHTTPClient(url: serverURL, session: session)
        let saved = file.load()
        state = saved?.serverURL == serverURL.absoluteString ? saved : nil
    }

    /// The server from Settings ▸ Jira (`claudeteam.jiraServerURL`); nil = none yet. Earlier versions had one built in:
    /// a Mac that signed in then keeps the server of that sign-in.
    public static func configuredServer(file: OAuthStateFile = OAuthStateFile()) -> URL? {
        (UserDefaults.standard.string(forKey: serverKey) ?? file.load()?.serverURL).flatMap(parseServer)
    }

    /// A complete web address, or nil.
    public static func parseServer(_ text: String) -> URL? {
        guard let u = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines)), let scheme = u.scheme?.lowercased(),
              ["https", "http"].contains(scheme), let host = u.host, !host.isEmpty else { return nil }
        return u
    }

    /// A server was entered in Settings.
    public nonisolated var isConfigured: Bool { serverURL != Self.noServer }

    public var hasToken: Bool { state?.tokens != nil }

    /// `serverURL` for callers in other modules (no await needed).
    public nonisolated var server: URL { serverURL }

    /// Jira's web site for issue links: the MCP host without a leading `mcp.` (mcp.jira.example.com → jira.example.com).
    public nonisolated var webBase: URL? {
        guard isConfigured, var host = serverURL.host else { return nil }
        if host.hasPrefix("mcp.") { host.removeFirst(4) }
        var c = URLComponents()
        c.scheme = "https"
        c.host = host
        return c.url
    }

    // MARK: Sign-in

    /// Opens the browser (through `openBrowser`) and waits for the redirect. Cancel the task to stop waiting.
    public func signIn(openBrowser: @escaping @Sendable (URL) -> Void) async throws {
        guard isConfigured else { throw JiraError.noServer }
        // 1. Ask the server without a token: its 401 names the protected-resource metadata.
        var challenge: String?
        mcp.reset()
        do {
            try await mcp.initialize(token: nil)
        } catch MCPHTTPError.unauthorized(let h) {
            challenge = h
        } catch MCPHTTPError.network(let s) {
            throw MCPHTTPError.network(s)
        } catch {
            // Some servers answer other errors before auth; discovery can still work from .well-known.
            DiagLog.shared.log("jira: probe without token failed: \(error)")
        }
        mcp.reset()

        // 2. Endpoints.
        var next = try await oauth.discover(serverURL: serverURL, wwwAuthenticate: challenge)

        // 3. Client registration: keep the old one while its port is free and the server is the same.
        var server: LoopbackServer?
        var registration: OAuthClientRegistration?
        if let old = state?.registration, state?.metadata.authorizationEndpoint == next.metadata.authorizationEndpoint,
           let s = try? LoopbackServer(port: old.port) {
            server = s
            registration = old
        }
        if registration == nil {
            let s = try LoopbackServer(port: 0)
            server = s
            registration = try await oauth.register(metadata: next.metadata,
                                                    redirectURI: "http://127.0.0.1:\(s.port)/callback",
                                                    port: s.port, scope: next.scope)
        }
        guard let server, let registration else { throw OAuthError.loopback("no listener") }
        defer { server.stop() }
        next.registration = registration

        // 4. Browser + PKCE.
        let verifier = PKCE.verifier()
        let csrf = PKCE.verifier()
        guard let url = oauth.authorizationURL(state: next, registration: registration,
                                               challenge: PKCE.challenge(verifier), csrf: csrf) else {
            throw OAuthError.discoveryFailed("bad authorization endpoint")
        }
        DiagLog.shared.log("jira: opening browser for sign-in (port \(registration.port))")
        openBrowser(url)
        let query = try await server.waitForCallback()
        if let e = query["error"] {
            throw OAuthError.authorizationDenied(query["error_description"] ?? e)
        }
        guard query["state"] == csrf else { throw OAuthError.stateMismatch }
        guard let code = query["code"], !code.isEmpty else { throw OAuthError.authorizationDenied("no code returned") }

        // 5. Token.
        next.tokens = try await oauth.exchange(code: code, verifier: verifier, state: next, registration: registration)
        state = next
        file.save(next)
        schemas = nil
        mcp.reset()
        DiagLog.shared.log("jira: signed in")
    }

    /// Forgets the token (the client registration is kept so the next sign-in skips registering).
    public func signOut() {
        state?.tokens = nil
        file.save(state)
        schemas = nil
        mcp.reset()
    }

    private func validToken(forceRefresh: Bool = false) async throws -> String {
        guard var s = state, let t = s.tokens else { throw JiraError.notSignedIn }
        guard forceRefresh || t.isExpired() else { return t.accessToken }
        guard let reg = s.registration, let rt = t.refreshToken else {
            signOut()
            throw JiraError.notSignedIn
        }
        do {
            s.tokens = try await oauth.refresh(state: s, registration: reg, refreshToken: rt)
        } catch OAuthError.refreshRejected(let why) {
            DiagLog.shared.log("jira: refresh rejected: \(why)")
            signOut()
            throw JiraError.notSignedIn
        }
        state = s
        file.save(s)
        return s.tokens!.accessToken
    }

    /// Runs `body` with a token; on 401 refreshes once and retries, then reports "not signed in".
    private func withToken<T>(_ body: (String) async throws -> T) async throws -> T {
        let token = try await validToken()
        do {
            return try await body(token)
        } catch MCPHTTPError.unauthorized {
            mcp.reset()
            let fresh = try await validToken(forceRefresh: true)
            do {
                return try await body(fresh)
            } catch MCPHTTPError.unauthorized {
                signOut()
                throw JiraError.notSignedIn
            }
        }
    }

    // MARK: Read (never a write tool)

    public static let assignedJQL = "assignee = currentUser() AND resolution = Unresolved ORDER BY updated DESC"
    public static let allAssignedJQL = "assignee = currentUser() ORDER BY updated DESC"
    static let listFields = "summary,status,priority,issuetype,assignee,created,updated,duedate,resolutiondate"

    public func search(jql: String, limit: Int = 50, extraFields: [String] = []) async throws -> JiraSearchResult {
        try await paged("jira_search", [
            (["jql", "query", "q"], .string(jql)),
            (["fields"], .string(([Self.listFields] + extraFields).joined(separator: ","))),
        ], required: ["jql"], max: limit)
    }

    /// Reads up to `max` issues page by page (`start_at`), each page as large as the tool's `limit` allows.
    private func paged(_ tool: String, _ args: [([String], JSONValue)], required: Set<String>, max: Int) async throws -> JiraSearchResult {
        var all: [JiraIssue] = []
        var total: Int?
        var raw: String?
        var start = 0
        while all.count < max {
            let want = max - all.count
            let result = try await call(tool, args + [
                (["limit", "max_results", "maxResults"], .number(Double(want))),
                (["start_at", "startAt"], .number(Double(start))),
            ], required: required)
            let page = JiraIssueParser.parse(toolResult: result, webBase: webBase)
            if page.issues.isEmpty {
                if all.isEmpty { raw = page.rawText }
                break
            }
            // A server without paging returns the same first page again: stop on repeats.
            let known = Set(all.map(\.key))
            let fresh = page.issues.filter { !known.contains($0.key) }
            if fresh.isEmpty { break }
            all += fresh
            total = page.total ?? total
            start += page.issues.count
            if let t = total, start >= t { break }
            if page.issues.count < min(want, 50) && total == nil { break }
            if schemas?[tool]?["start_at"] == nil && schemas?[tool]?["startAt"] == nil { break }
        }
        return JiraSearchResult(issues: Array(all.prefix(max)), total: total, rawText: raw)
    }

    /// Boards by project key (`ABC`) or by name.
    public func boards(matching query: String) async throws -> [JiraBoard] {
        let q = query.trimmingCharacters(in: .whitespaces)
        let isKey = !q.isEmpty && q.allSatisfy { $0.isUppercase || $0.isNumber || $0 == "_" }
        let result = try await call("jira_get_agile_boards", [
            (isKey ? ["project_key", "projectKey"] : ["board_name", "boardName", "name"], .string(q)),
            (["limit", "max_results"], .number(50)),
        ], required: [])
        return JiraAgileParser.boards(MCPHTTPClient.json(of: result))
    }

    public func sprints(boardId: String, state: String = "active") async throws -> [JiraSprint] {
        let result = try await call("jira_get_sprints_from_board", [
            (["board_id", "boardId"], .string(boardId)),
            (["state"], .string(state)),
            (["limit", "max_results"], .number(50)),
        ], required: ["board_id"])
        return JiraAgileParser.sprints(MCPHTTPClient.json(of: result))
    }

    public func sprintIssues(sprintId: String, limit: Int = 300, extraFields: [String] = []) async throws -> JiraSearchResult {
        try await paged("jira_get_sprint_issues", [
            (["sprint_id", "sprintId"], .string(sprintId)),
            (["fields"], .string(([Self.listFields] + extraFields).joined(separator: ","))),
        ], required: ["sprint_id"], max: limit)
    }

    public func issue(key: String) async throws -> JiraIssueDetail {
        let result = try await call("jira_get_issue", [
            (["issue_key", "issueKey", "key"], .string(key)),
            (["comment_limit", "commentLimit"], .number(30)),
            (["expand"], .string("renderedFields")),
        ], required: ["issue_key"])
        guard let v = MCPHTTPClient.json(of: result), let d = JiraAgileParser.detail(v, webBase: webBase) else {
            throw MCPHTTPError.badResponse(MCPHTTPClient.text(of: result) ?? "no issue")
        }
        return d
    }

    /// An avatar image from Jira's web site. Jira answers its anonymous "?" picture unless the request carries
    /// the Jira web session (cookies from "Sign in to Jira web", the MCP token is not accepted there), so
    /// without a session nothing is fetched and the caller shows initials.
    public func avatar(_ url: URL) async -> Data? {
        if let d = avatarCache[url] { return d }
        guard JiraWebSession.hasSession(for: url) else { return nil }
        let req = URLRequest(url: url, timeoutInterval: 15)
        guard let (data, resp) = try? await mcp.session.data(for: req), let http = resp as? HTTPURLResponse else { return nil }
        let type = (http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
        if !avatarLogged {
            avatarLogged = true
            DiagLog.shared.log("jira avatar: HTTP \(http.statusCode) \(type) \(data.count) bytes, final \(http.url?.host ?? "")\(http.url?.path ?? "")")
        }
        guard http.statusCode == 200, type.hasPrefix("image/") else { return nil }
        avatarCache[url] = data
        return data
    }

    public func clearAvatarCache() { avatarCache = [:] }

    /// Id of the story points field (e.g. `customfield_10002`), found by name with `jira_search_fields`.
    public func findStoryPointsField() async throws -> String? {
        let result = try await call("jira_search_fields", [
            (["keyword", "query"], .string("story point")),
            (["limit"], .number(20)),
        ], required: ["keyword"])
        let fields = JiraAgileParser.list(MCPHTTPClient.json(of: result), ["fields", "results"]).compactMap { f -> (String, String)? in
            guard let id = f["id"]?.stringValue ?? f["key"]?.stringValue, let name = f["name"]?.stringValue else { return nil }
            return (id, name.lowercased())
        }
        return (fields.first { $0.1 == "story points" } ?? fields.first { $0.1.contains("story point") && !$0.1.contains("estimate") }
                ?? fields.first { $0.1.contains("story point") })?.0
    }

    /// When the issue entered its current status (nil when the server does not say).
    public func enteredCurrentStatus(key: String, status: String?) async throws -> Date? {
        let result = try await call("jira_get_issue_dates", [
            (["issue_key", "issueKey"], .string(key)),
            (["include_status_changes"], .bool(true)),
            (["include_status_summary"], .bool(false)),
        ], required: ["issue_key"])
        return JiraHealthParser.enteredCurrentStatus(MCPHTTPClient.json(of: result), status: status)
    }

    /// Linked PRs, commits and branches, 20 issues per call.
    public func devInfo(keys: [String]) async throws -> [String: JiraDevInfo] {
        var out: [String: JiraDevInfo] = [:]
        var start = 0
        while start < keys.count {
            let chunk = keys[start..<min(start + 20, keys.count)]
            start += 20
            let result = try await call("jira_get_issues_development_info", [
                (["issue_keys", "issueKeys"], .string(chunk.joined(separator: ","))),
            ], required: ["issue_keys"])
            out.merge(JiraHealthParser.devInfo(MCPHTTPClient.json(of: result))) { $1 }
        }
        return out
    }

    // MARK: Read tools for threads (jira_read)

    /// A tool threads may call through the app: its name must read as a read (jira_get_…, jira_search…,
    /// jira_batch_get_…) and the server must not mark it as writing. Everything else is refused, whatever it is called.
    public static func isReadTool(_ name: String, annotations: JSONValue? = nil) -> Bool {
        let n = name.lowercased()
        guard ["jira_get_", "jira_search", "jira_batch_get_"].contains(where: { n.hasPrefix($0) }) else { return false }
        if annotations?["readOnlyHint"]?.boolValue == false { return false }
        if annotations?["destructiveHint"]?.boolValue == true { return false }
        return true
    }

    /// The server's read tools: name, description and argument schema, for a thread that asks what it can call.
    public func readTools() async throws -> JSONValue {
        try await withToken { (token: String) -> JSONValue in
            _ = try await toolSchemas(token: token)
            let tools = toolDefs.compactMap { t -> JSONValue? in
                guard let name = t["name"]?.stringValue, Self.isReadTool(name, annotations: t["annotations"]) else { return nil }
                var o: [String: JSONValue] = ["name": .string(name)]
                if let d = t["description"]?.stringValue { o["description"] = .string(String(d.prefix(600))) }
                if let props = t["inputSchema"]?["properties"] { o["arguments"] = props }
                if let req = t["inputSchema"]?["required"] { o["required"] = req }
                return .object(o)
            }
            return .array(tools)
        }
    }

    /// A tool `jira_write` may call: any tool of the server that is not a
    /// read, except deletes (`jira_delete_issue`…), which the user does in Jira.
    public static func isWriteTool(_ name: String, annotations: JSONValue? = nil) -> Bool {
        let n = name.lowercased()
        return n.hasPrefix("jira_") && !isReadTool(name, annotations: annotations) && !n.contains("delete")
            && !n.hasPrefix("jira_download")
    }

    /// The write tools `jira_write` accepts, with their arguments (names only, no call).
    public func writeTools() async throws -> JSONValue {
        try await withToken { (token: String) -> JSONValue in
            _ = try await toolSchemas(token: token)
            return .array(toolDefs.compactMap { t -> JSONValue? in
                guard let name = t["name"]?.stringValue, Self.isWriteTool(name, annotations: t["annotations"]) else { return nil }
                var o: [String: JSONValue] = ["name": .string(name)]
                if let d = t["description"]?.stringValue { o["description"] = .string(String(d.prefix(600))) }
                if let props = t["inputSchema"]?["properties"] { o["arguments"] = props }
                if let req = t["inputSchema"]?["required"] { o["required"] = req }
                return .object(o)
            })
        }
    }

    /// Calls one read tool for a thread and returns its text. Numbers are clamped to the schema (limit ≤ 50).
    public func callReadTool(_ tool: String, arguments: JSONValue) async throws -> String {
        try await callTool(tool, arguments: arguments, write: false)
    }

    /// Calls one write tool (`jira_write`, only when the user asked for the change).
    public func callWriteTool(_ tool: String, arguments: JSONValue) async throws -> String {
        try await callTool(tool, arguments: arguments, write: true)
    }

    private func callTool(_ tool: String, arguments: JSONValue, write: Bool) async throws -> String {
        try await withToken { (token: String) -> String in
            let schemas = try await toolSchemas(token: token)
            let def = toolDefs.first { $0["name"]?.stringValue == tool }
            let ok = write ? Self.isWriteTool(tool, annotations: def?["annotations"])
                           : Self.isReadTool(tool, annotations: def?["annotations"])
            guard ok else { throw write ? JiraError.notWriteTool(tool) : JiraError.notReadTool(tool) }
            guard let props = schemas[tool] else { throw JiraError.noTool(tool) }
            var out: [String: JSONValue] = [:]
            for (k, v) in arguments.objectValue ?? [:] {
                out[k] = Self.clamp(Self.coerce(v, to: Self.type(of: props[k])), to: props[k])
            }
            let result = try await mcp.callTool(tool, arguments: .object(out), token: token)
            if let t = MCPHTTPClient.text(of: result) { return t }
            return MCPHTTPClient.json(of: result)?.compactString() ?? result.compactString()
        }
    }

    /// Calls a tool with arguments named as its input schema names them: each entry gives candidate names
    /// (the first one the schema has wins; `required` ones fall back to the first candidate) and a value,
    /// turned into a number or a string to match the schema's type.
    private func call(_ tool: String, _ args: [([String], JSONValue)], required: Set<String>) async throws -> JSONValue {
        try await withToken { (token: String) -> JSONValue in
            let schemas = try await toolSchemas(token: token)
            guard let props = schemas[tool] else { throw JiraError.noTool(tool) }
            var out: [String: JSONValue] = [:]
            for (names, value) in args {
                guard let name = names.first(where: { props[$0] != nil }) ?? (required.contains(names[0]) ? names[0] : nil) else { continue }
                out[name] = Self.clamp(Self.coerce(value, to: Self.type(of: props[name])), to: props[name])
            }
            return try await mcp.callTool(tool, arguments: .object(out), token: token)
        }
    }

    /// The schema's `type`, also inside `anyOf` (pydantic writes optional values as `anyOf: [{type}, {type: null}]`).
    static func type(of schema: JSONValue?) -> String? {
        if let t = schema?["type"]?.stringValue { return t }
        return schema?["anyOf"]?.arrayValue?.compactMap { $0["type"]?.stringValue }.first { $0 != "null" }
    }

    /// Keeps a number inside the schema's `minimum`/`maximum` (e.g. `limit` ≤ 50).
    static func clamp(_ v: JSONValue, to schema: JSONValue?) -> JSONValue {
        guard case .number(var n) = v else { return v }
        let parts = [schema].compactMap { $0 } + (schema?["anyOf"]?.arrayValue ?? [])
        for p in parts {
            if let m = p["maximum"]?.doubleValue { n = Swift.min(n, m) }
            if let m = p["exclusiveMaximum"]?.doubleValue { n = Swift.min(n, m - 1) }
            if let m = p["minimum"]?.doubleValue { n = Swift.max(n, m) }
        }
        return .number(n)
    }

    static func coerce(_ v: JSONValue, to type: String?) -> JSONValue {
        switch (type, v) {
        case ("integer", .string(let s)), ("number", .string(let s)): return Double(s).map { .number($0) } ?? v
        case ("string", .number(let n)): return .string(n == n.rounded() ? String(Int(n)) : String(n))
        case ("array", .string(let s)): return .array(s.split(separator: ",").map { .string(String($0)) })
        default: return v
        }
    }

    /// Input-schema properties of every tool, read once per sign-in.
    private func toolSchemas(token: String) async throws -> [String: [String: JSONValue]] {
        if let schemas { return schemas }
        let list = try await mcp.request("tools/list", params: nil, token: token)
        var out: [String: [String: JSONValue]] = [:]
        for t in list["tools"]?.arrayValue ?? [] {
            guard let name = t["name"]?.stringValue else { continue }
            out[name] = t["inputSchema"]?["properties"]?.objectValue ?? [:]
        }
        toolDefs = list["tools"]?.arrayValue ?? []
        schemas = out
        return out
    }
}
