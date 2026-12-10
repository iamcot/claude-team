import XCTest
@testable import ClaudeTeamCore

final class JiraTests: XCTestCase {
    func testBearerParams() {
        let p = OAuthClient.bearerParams(#"Bearer error="invalid_token", resource_metadata="https://x.example/.well-known/oauth-protected-resource/mcp", scope=read"#)
        XCTAssertEqual(p["resource_metadata"], "https://x.example/.well-known/oauth-protected-resource/mcp")
        XCTAssertEqual(p["scope"], "read")
        XCTAssertEqual(p["error"], "invalid_token")
        XCTAssertTrue(OAuthClient.bearerParams("Basic realm=x").isEmpty)
    }

    func testWellKnownKeepsPath() {
        let u = OAuthClient.wellKnown(URL(string: "https://mcp.example/mcp")!, "oauth-protected-resource")
        XCTAssertEqual(u?.absoluteString, "https://mcp.example/.well-known/oauth-protected-resource/mcp")
        let root = OAuthClient.wellKnown(URL(string: "https://auth.example")!, "oauth-authorization-server")
        XCTAssertEqual(root?.absoluteString, "https://auth.example/.well-known/oauth-authorization-server")
    }

    func testPKCEChallengeMatchesRFC7636Example() {
        XCTAssertEqual(PKCE.challenge("dBjftJeZ4CVP-mJ92K9ZhWsl8jNoO0Bt3d_Y0rHG1dQ"), "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
    }

    func testSSEMessages() {
        let body = "event: message\r\ndata: {\"jsonrpc\":\"2.0\",\"id\":3,\r\ndata: \"result\":{}}\r\n\r\n: ping\n\n"
        let msgs = MCPHTTPClient.sseMessages(Data(body.utf8))
        XCTAssertEqual(msgs.count, 1)
        XCTAssertEqual(msgs.first?["id"]?.intValue, 3)
    }

    func testParseSimplifiedIssues() {
        let text = """
        {"total": 2, "issues": [
          {"key": "ABC-1", "summary": "Fix login", "status": {"name": "In Progress", "category": "indeterminate"},
           "issue_type": {"name": "Bug"}, "priority": {"name": "High"}, "updated": "2026-12-10T07:30:04.000+0000"},
          {"key": "XYZ-22", "summary": "Docs", "status": "Open"}
        ]}
        """
        let result: JSONValue = ["content": [["type": "text", "text": .string(text)]]]
        let r = JiraIssueParser.parse(toolResult: result, webBase: URL(string: "https://jira.example"))
        XCTAssertEqual(r.total, 2)
        XCTAssertEqual(r.issues.map(\.key), ["ABC-1", "XYZ-22"])
        XCTAssertEqual(r.issues[0].status, "In Progress")
        XCTAssertEqual(r.issues[0].statusCategory, "indeterminate")
        XCTAssertEqual(r.issues[0].type, "Bug")
        XCTAssertNotNil(r.issues[0].updated)
        XCTAssertEqual(r.issues[1].url?.absoluteString, "https://jira.example/browse/XYZ-22")
        XCTAssertEqual(r.issues[1].project, "XYZ")
    }

    func testParseRestIssues() {
        let text = """
        {"issues": [{"key": "P-9", "self": "https://jira.example/rest/api/2/issue/1",
          "fields": {"summary": "S", "status": {"name": "Done", "statusCategory": {"key": "done"}}, "issuetype": {"name": "Task"}}}]}
        """
        let result: JSONValue = ["content": [["type": "text", "text": .string(text)]]]
        let r = JiraIssueParser.parse(toolResult: result, webBase: nil)
        XCTAssertEqual(r.issues.first?.statusCategory, "done")
        XCTAssertEqual(r.issues.first?.url?.absoluteString, "https://jira.example/browse/P-9")
    }

    func testUnreadableTextIsKept() {
        let result: JSONValue = ["content": [["type": "text", "text": "No issues found"]]]
        let r = JiraIssueParser.parse(toolResult: result, webBase: nil)
        XCTAssertTrue(r.issues.isEmpty)
        XCTAssertEqual(r.rawText, "No issues found")
    }

    func testStateFileRoundTripIsPrivate() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let f = OAuthStateFile(url: dir.appendingPathComponent("jira/auth.json"))
        let m = OAuthServerMetadata(issuer: nil, authorizationEndpoint: "https://a/authorize", tokenEndpoint: "https://a/token",
                                    registrationEndpoint: nil, scopesSupported: nil)
        let s = OAuthState(serverURL: "https://mcp/mcp", resource: nil, scope: nil, metadata: m, registration: nil,
                           tokens: OAuthTokens(accessToken: "t", refreshToken: "r", expiresAt: Date(timeIntervalSince1970: 100), scope: nil))
        f.save(s)
        XCTAssertEqual(f.load(), s)
        let perms = try FileManager.default.attributesOfItem(atPath: f.url.path)[.posixPermissions] as? Int
        XCTAssertEqual(perms, 0o600)
        XCTAssertTrue(s.tokens!.isExpired())
        f.save(nil)
        XCTAssertNil(f.load())
    }
}
