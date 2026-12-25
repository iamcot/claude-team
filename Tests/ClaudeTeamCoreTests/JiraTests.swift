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

    func testServerIsNeverBuiltIn() throws {
        let saved = UserDefaults.standard.string(forKey: JiraClient.serverKey)
        UserDefaults.standard.removeObject(forKey: JiraClient.serverKey)
        defer { UserDefaults.standard.set(saved, forKey: JiraClient.serverKey) }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let f = OAuthStateFile(url: dir.appendingPathComponent("jira/auth.json"))
        XCTAssertNil(JiraClient.configuredServer(file: f))
        XCTAssertFalse(JiraClient(serverURL: nil, file: f).isConfigured)
        XCTAssertNil(JiraClient(serverURL: nil, file: f).webBase)
        // A sign-in of an earlier version keeps its server.
        let m = OAuthServerMetadata(issuer: nil, authorizationEndpoint: "https://a/authorize", tokenEndpoint: "https://a/token",
                                    registrationEndpoint: nil, scopesSupported: nil)
        f.save(OAuthState(serverURL: "https://mcp.jira.example/mcp", resource: nil, scope: nil, metadata: m, registration: nil, tokens: nil))
        let url = JiraClient.configuredServer(file: f)
        XCTAssertEqual(url?.absoluteString, "https://mcp.jira.example/mcp")
        XCTAssertEqual(JiraClient(serverURL: url, file: f).webBase?.absoluteString, "https://jira.example")
        XCTAssertNil(JiraClient.parseServer("jira"))
    }

    func testPKCEChallengeMatchesRFC7636Example() {
        XCTAssertEqual(PKCE.challenge("dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"), "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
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

    func testParseBoardsAndSprints() {
        let boards = JiraAgileParser.boards(JSONValue.parse(#"[{"id": "42", "name": "ABC board", "type": "scrum"}, {"id": 7, "name": "Other"}]"#))
        XCTAssertEqual(boards.map(\.id), ["42", "7"])
        let sprints = JiraAgileParser.sprints(JSONValue.parse(#"{"values": [{"id": 9, "name": "Sprint 12", "state": "ACTIVE", "startDate": "2026-12-01T08:00:00.000Z", "endDate": "2026-12-14T08:00:00.000Z", "goal": ""}]}"#))
        XCTAssertEqual(sprints.first?.id, "9")
        XCTAssertEqual(sprints.first?.state, "active")
        XCTAssertNotNil(sprints.first?.end)
        XCTAssertNil(sprints.first?.goal)
    }

    func testParseIssueDetail() {
        let v = JSONValue.parse(#"""
        {"key": "A-1", "summary": "S", "assignee": {"display_name": "Jane Doe"}, "reporter": {"displayName": "Bob"},
         "description": "Text", "labels": ["x", "y"],
         "comments": [{"id": "5", "author": {"display_name": "Bob"}, "body": "Hi", "created": "2026-12-09T10:00:00.000+0000"}],
         "subtasks": [{"key": "A-2", "summary": "Sub"}],
         "issuelinks": [{"type": {"name": "Blocks", "outward": "blocks"}, "outward_issue": {"key": "B-3", "summary": "Other"}}]}
        """#)!
        let d = JiraAgileParser.detail(v, webBase: nil)
        XCTAssertEqual(d?.issue.assignee, "Jane Doe")
        XCTAssertEqual(d?.reporter, "Bob")
        XCTAssertEqual(d?.labels, ["x", "y"])
        XCTAssertEqual(d?.comments.first?.body, "Hi")
        XCTAssertEqual(d?.related.map { $0.relation }, ["Subtask", "blocks"])
    }

    func testADFText() {
        let v = JSONValue.parse(#"{"type": "doc", "content": [{"type": "paragraph", "content": [{"type": "text", "text": "Hello"}]}]}"#)
        XCTAssertEqual(JiraAgileParser.text(v), "Hello")
    }

    func testCoerceArgumentTypes() {
        XCTAssertEqual(JiraClient.coerce("42", to: "integer"), .number(42))
        XCTAssertEqual(JiraClient.coerce(.number(42), to: "string"), "42")
        XCTAssertEqual(JiraClient.coerce("x", to: nil), "x")
    }

    func testMcpAtlassianTimestampAndUnassigned() {
        XCTAssertNotNil(JiraIssueParser.parseDate("2026-12-10 07:30:04 UTC"))
        XCTAssertNotNil(JiraIssueParser.parseDate("2026-12-10 07:30:04 XYZT"))
        let v = JSONValue.parse(#"{"key": "A-1", "summary": "S", "assignee": {"display_name": "Unassigned"}}"#)!
        XCTAssertNil(JiraIssueParser.issue(from: v, webBase: nil)?.assignee)
    }

    func testDevInfoAndDates() {
        let dev = JiraHealthParser.devInfo(JSONValue.parse(#"""
        [{"issue_key": "A-1", "pullRequests": [{"status": "MERGED"}, {"status": "OPEN"}], "commits": [{}, {}], "branches": []},
         {"issue_key": "A-2", "error": "boom", "pullRequests": []}]
        """#))
        XCTAssertEqual(dev["A-1"], JiraDevInfo(openPRs: 1, mergedPRs: 1, commits: 2))
        XCTAssertNil(dev["A-2"])
        let dates = JSONValue.parse(#"""
        {"issue_key": "A-1", "current_status": "In Review", "status_changes": [
          {"status": "Open", "entered_at": "2026-12-01T08:00:00+00:00", "exited_at": "2026-12-02T08:00:00+00:00"},
          {"status": "In Review", "entered_at": "2026-12-05T08:00:00+00:00"}]}
        """#)
        XCTAssertEqual(JiraHealthParser.enteredCurrentStatus(dates, status: nil), JiraIssueParser.parseDate("2026-12-05T08:00:00+00:00"))
    }

    func testHealthAndChanges() {
        let now = JiraIssueParser.parseDate("2026-12-10T12:00:00+00:00")!
        let start = JiraIssueParser.parseDate("2026-12-01T00:00:00+00:00")!
        let sprint = JiraSprint(id: "1", name: "S", state: "active", start: start, end: nil, goal: nil)
        let a = JiraIssue(key: "A-1", summary: "a", status: "In Progress", statusCategory: "in progress", assignee: "Me")
        let b = JiraIssue(key: "A-2", summary: "b", status: "Done", statusCategory: "done", assignee: "You",
                          created: JiraIssueParser.parseDate("2026-12-03T00:00:00+00:00"))
        let h = JiraSprintHealth.compute(issues: [a, b], sprint: sprint,
                                         entered: ["A-1": JiraIssueParser.parseDate("2026-12-04T00:00:00+00:00")!],
                                         dev: ["A-1": JiraDevInfo(), "A-2": JiraDevInfo(openPRs: 1)],
                                         snapshots: [:], now: now)
        XCTAssertEqual(h.stuck.map(\.issue.key), ["A-1"])
        XCTAssertEqual(Set(h.mismatches.map(\.issue.key)), ["A-1", "A-2"])
        XCTAssertEqual(h.addedLate.map(\.key), ["A-2"])
        XCTAssertEqual(h.workload.first?.person, "Me")

        let yesterday = JiraSnapshotStore.dayString(now.addingTimeInterval(-86400))
        var old = a
        old.status = "Open"
        let snaps: [String: JiraSnapshotStore.Day] = [yesterday: ["A-1": JiraSnapshotEntry(old), "A-9": JiraSnapshotEntry(old)]]
        let c = JiraSprintChanges.compute(issues: [a, b], snapshots: snaps, now: now)
        XCTAssertEqual(c.since, yesterday)
        XCTAssertEqual(c.moved.map(\.issue.key), ["A-1"])
        XCTAssertEqual(c.added.map(\.key), ["A-2"])
        XCTAssertEqual(c.removed.map { $0.key }, ["A-9"])
    }

    func testClampToSchema() {
        let schema = JSONValue.parse(#"{"anyOf": [{"type": "integer", "maximum": 50, "minimum": 1}, {"type": "null"}]}"#)
        XCTAssertEqual(JiraClient.type(of: schema), "integer")
        XCTAssertEqual(JiraClient.clamp(.number(200), to: schema), .number(50))
        XCTAssertEqual(JiraClient.clamp(.number(0), to: schema), .number(1))
        XCTAssertEqual(JiraClient.clamp("x", to: schema), "x")
    }

    func testBurndown() {
        let d = { (s: String) in JiraIssueParser.parseDate(s)! }
        let issues = [
            JiraIssue(key: "A-1", summary: "", statusCategory: "done", resolved: d("2026-12-02T12:00:00+00:00")),
            JiraIssue(key: "A-2", summary: "", statusCategory: "to do"),
            JiraIssue(key: "A-3", summary: "", statusCategory: "done", updated: d("2026-12-03T12:00:00+00:00")),
        ]
        let pts = JiraBurndown.points(issues: issues, start: d("2026-12-01T12:00:00+00:00"), end: d("2026-12-10T12:00:00+00:00"),
                                      now: d("2026-12-04T12:00:00+00:00"))
        XCTAssertEqual(pts.map(\.remaining), [3, 2, 1, 1])
        var pi = issues
        pi[0].points = 5; pi[1].points = 3; pi[2].points = 2
        let byPts = JiraBurndown.points(issues: pi, start: d("2026-12-01T12:00:00+00:00"), end: d("2026-12-10T12:00:00+00:00"),
                                        now: d("2026-12-04T12:00:00+00:00"), byPoints: true)
        XCTAssertEqual(byPts.map(\.remaining), [10, 5, 3, 3])
        XCTAssertEqual(JiraIssueParser.number(in: JSONValue.parse(#"{"customfield_1": {"value": 5.0, "name": "Story Points"}}"#), field: "customfield_1"), 5)
    }

    func testCleanJiraMarkdown() {
        XCTAssertEqual(JiraMarkdown.clean(#"\*\*Background:\*\*"#), "**Background:**")
        XCTAssertEqual(JiraMarkdown.clean(#"{\*\*}Team Docs{\*\*}:"#), "**Team Docs**:")
        XCTAssertEqual(JiraMarkdown.clean(#"\* value help"#), "- value help")
        XCTAssertEqual(JiraMarkdown.clean(#"\*\*\*\* configure"#), "  - configure")
        XCTAssertEqual(JiraMarkdown.clean("|Performance| ** | ** |"), "|Performance|  |  |")
    }

    func testPromptsAndKeys() {
        XCTAssertEqual(JiraPrompts.issueKeys(in: "ABC-103: fix sort, see AB_C-2"), ["ABC-103", "AB_C-2"])
        let i = JiraIssue(key: "A-1", summary: "Fix it", status: "Open", assignee: "Me")
        let p = JiraPrompts.workOn(i, detail: nil)
        XCTAssertTrue(p.contains("A-1: Fix it"))
        XCTAssertTrue(p.contains("Do not change anything in Jira"))
        let ctx = JiraPrompts.sprintContext(sprint: nil, issues: [i], health: nil, changes: nil, teamFilter: "component = X",
                                            byPoints: false, me: "Me")
        XCTAssertTrue(ctx.contains("- A-1 | Open | Me | - | - | Fix it"))
        XCTAssertTrue(ctx.contains("0 of 1 issues done"))
    }

    func testThreadToolsReadAndWriteSplit() {
        XCTAssertTrue(JiraClient.isReadTool("jira_search"))
        XCTAssertTrue(JiraClient.isReadTool("jira_get_issue", annotations: ["readOnlyHint": true]))
        XCTAssertTrue(JiraClient.isReadTool("jira_batch_get_changelogs"))
        XCTAssertFalse(JiraClient.isReadTool("jira_create_issue"))
        XCTAssertFalse(JiraClient.isReadTool("jira_get_issue", annotations: ["readOnlyHint": false]))
        XCTAssertTrue(JiraClient.isWriteTool("jira_create_issue"))
        XCTAssertTrue(JiraClient.isWriteTool("jira_add_comment"))
        XCTAssertFalse(JiraClient.isWriteTool("jira_delete_issue"))
        XCTAssertFalse(JiraClient.isWriteTool("jira_search"))
        XCTAssertFalse(JiraClient.isWriteTool("jira_download_attachments"))
        XCTAssertTrue(ClaudeTeamTools.names.contains("jira_read"))
        XCTAssertTrue(ClaudeTeamTools.names.contains("jira_write"))
    }
}
