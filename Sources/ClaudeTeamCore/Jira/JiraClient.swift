import Foundation

public enum JiraError: Error, LocalizedError, Equatable {
    case notSignedIn
    case noSearchTool

    public var errorDescription: String? {
        switch self {
        case .notSignedIn: return "Sign in to Jira to see your issues."
        case .noSearchTool: return "The Jira server has no jira_search tool."
        }
    }
}

/// The company Jira MCP server, used read-only: sign in (OAuth + DCR + PKCE, loopback redirect),
/// keep and refresh the token, search issues with `jira_search`. Write tools are never called.
public actor JiraClient {
    public static let defaultServer = URL(string: "https://mcp.jira.tools.sap/mcp")!
    public static let serverKey = "claudeteam.jiraServerURL"

    public let serverURL: URL
    private let file: OAuthStateFile
    private let oauth: OAuthClient
    private let mcp: MCPHTTPClient
    private var state: OAuthState?
    /// Property names of `jira_search`'s input schema (read once per sign-in).
    private var searchProps: Set<String>?

    public init(serverURL: URL = JiraClient.configuredServer(), file: OAuthStateFile = OAuthStateFile(),
                session: URLSession = .shared) {
        self.serverURL = serverURL
        self.file = file
        oauth = OAuthClient(session: session)
        mcp = MCPHTTPClient(url: serverURL, session: session)
        let saved = file.load()
        state = saved?.serverURL == serverURL.absoluteString ? saved : nil
    }

    /// `UserDefaults` `claudeteam.jiraServerURL` overrides the default server.
    public static func configuredServer() -> URL {
        UserDefaults.standard.string(forKey: serverKey).flatMap { URL(string: $0) } ?? defaultServer
    }

    public var hasToken: Bool { state?.tokens != nil }

    /// `serverURL` for callers in other modules (no await needed).
    public nonisolated var server: URL { serverURL }

    /// Jira's web site for issue links: the MCP host without a leading `mcp.` (mcp.jira.tools.sap → jira.tools.sap).
    public nonisolated var webBase: URL? {
        guard var host = serverURL.host else { return nil }
        if host.hasPrefix("mcp.") { host.removeFirst(4) }
        var c = URLComponents()
        c.scheme = "https"
        c.host = host
        return c.url
    }

    // MARK: Sign-in

    /// Opens the browser (through `openBrowser`) and waits for the redirect. Cancel the task to stop waiting.
    public func signIn(openBrowser: @escaping @Sendable (URL) -> Void) async throws {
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
        searchProps = nil
        mcp.reset()
        DiagLog.shared.log("jira: signed in")
    }

    /// Forgets the token (the client registration is kept so the next sign-in skips registering).
    public func signOut() {
        state?.tokens = nil
        file.save(state)
        searchProps = nil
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

    // MARK: Read

    public static let assignedJQL = "assignee = currentUser() AND resolution = Unresolved ORDER BY updated DESC"
    public static let allAssignedJQL = "assignee = currentUser() ORDER BY updated DESC"

    public func search(jql: String, limit: Int = 50) async throws -> JiraSearchResult {
        try await withToken { (token: String) -> JiraSearchResult in
            let props = try await searchProperties(token: token)
            var args: [String: JSONValue] = [:]
            let jqlKey = ["jql", "query", "q"].first(where: { props.contains($0) }) ?? "jql"
            args[jqlKey] = .string(jql)
            if let k = ["limit", "max_results", "maxResults"].first(where: { props.contains($0) }) {
                args[k] = .number(Double(limit))
            }
            if props.contains("fields") {
                args["fields"] = "summary,status,priority,issuetype,updated,duedate"
            }
            let result = try await mcp.callTool("jira_search", arguments: .object(args), token: token)
            return JiraIssueParser.parse(toolResult: result, webBase: webBase)
        }
    }

    private func searchProperties(token: String) async throws -> Set<String> {
        if let searchProps { return searchProps }
        let list = try await mcp.request("tools/list", params: nil, token: token)
        guard let tool = list["tools"]?.arrayValue?.first(where: { $0["name"]?.stringValue == "jira_search" }) else {
            throw JiraError.noSearchTool
        }
        let props = Set(tool["inputSchema"]?["properties"]?.objectValue?.keys.map { $0 } ?? [])
        searchProps = props
        return props
    }
}
