import XCTest
@testable import ClaudeTeamCore

/// ChatSession + AppRouter + socket + claudeteam-mcp thật + claude giả (Tests/Fixtures/fake_claude.py).
@MainActor
final class ChatSessionTests: XCTestCase {
    static let fixture = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Fixtures/fake_claude.py").path

    var home: URL!
    var runDir: URL!
    var server: AppSocketServer!
    var broker: PermissionBroker!
    var mcpBinary: String!

    override func setUp() async throws {
        let bin = Bundle(for: ChatSessionTests.self).bundleURL.deletingLastPathComponent()
            .appendingPathComponent("claudeteam-mcp").path
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: bin), "không thấy \(bin)")
        mcpBinary = bin
        home = FileManager.default.temporaryDirectory.appendingPathComponent("ct-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        runDir = URL(fileURLWithPath: "/tmp/ctc-\(UUID().uuidString.prefix(8))", isDirectory: true)
        // Không áp chính sách vai trò ở đây (orchestrator giờ không được dùng Bash); test này chỉ kiểm luồng thẻ duyệt.
        broker = PermissionBroker(timeout: 20)
        let router = AppRouter(broker: broker)
        server = AppSocketServer(runDirectory: runDir, dispatcher: router.dispatcher)
        try server.start()
    }

    override func tearDown() async throws {
        server?.stop()
        if let runDir { try? FileManager.default.removeItem(at: runDir) }
        if let home { try? FileManager.default.removeItem(at: home) }
    }

    private func makeSession(sessionId: String? = nil, role: String? = "ROLE-TEST") -> ChatSession {
        let ctx = LaunchContext(claudePath: "/usr/bin/env", mcpBinaryPath: mcpBinary,
                                socketPath: server.socketPath, token: server.token)
        let project = Project(id: "p1", name: "demo", folder: home.path)
        let homePath = home.path
        let s = ChatSession(threadId: ThreadIdentity.orchestrator(projectId: "p1"), sessionId: sessionId,
                            model: "sonnet", rolePrompt: role) { model in
            var c = SessionFactory.orchestrator(ctx, project: project, model: model)
            c.launchPrefix = ["python3", Self.fixture]
            c.environment = ["HOME": homePath]
            return c
        }
        let broker = self.broker!
        broker.onAsk = { ask in
            DispatchQueue.main.async { MainActor.assumeIsolated { s.addPermission(ask) } }
        }
        broker.onResolved = { ask, outcome in
            DispatchQueue.main.async { MainActor.assumeIsolated { s.resolvePermission(id: ask.id, outcome: outcome) } }
        }
        return s
    }

    private func waitUntil(_ timeout: TimeInterval = 15, _ cond: () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if cond() { return true }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        return cond()
    }

    private func assistantTexts(_ s: ChatSession) -> [String] {
        s.items.filter { $0.kind == .assistant }.map(\.text)
    }

    private func storedUserTexts(sessionId: String) -> [String] {
        let url = home.appendingPathComponent(".claude/projects/-fake/\(sessionId).jsonl")
        guard let data = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        return data.split(separator: "\n").compactMap { JSONValue.parse(String($0))?["u"]?.stringValue }
    }

    func testRoleOnFirstMessageThenResume() async throws {
        let s = makeSession()
        var saved: String?
        s.onSessionId = { saved = $0 }
        s.send("Reply with exactly: one")
        let gotOne = await waitUntil { self.assistantTexts(s) == ["one"] && s.state == .idle }
        XCTAssertTrue(gotOne, "\(s.items)")
        s.send("Reply with exactly: two")
        let gotTwo = await waitUntil { self.assistantTexts(s) == ["one", "two"] && s.state == .idle }
        XCTAssertTrue(gotTwo, "\(s.items)")
        XCTAssertEqual(s.items.filter { $0.kind == .user }.map(\.text),
                       ["Reply with exactly: one", "Reply with exactly: two"])
        XCTAssertEqual(s.runningModel, "fake")
        XCTAssertEqual(s.lastUsage?.cacheReadInputTokens, 900)

        let sid = try XCTUnwrap(saved)
        let stored = storedUserTexts(sessionId: sid)
        XCTAssertEqual(stored.count, 2)
        XCTAssertTrue(stored[0].hasPrefix("[now "), stored[0])
        XCTAssertTrue(stored[0].contains("<claudeteam-role>\nROLE-TEST\n</claudeteam-role>"), stored[0])
        XCTAssertFalse(stored[1].contains("claudeteam-role"), stored[1])
        s.stop()
        _ = await waitUntil { s.state == .stopped }

        // Mở lại: resume đúng phiên, gửi lại vai trò (vai trò có thể đã đổi theo bản app mới).
        let s2 = makeSession(sessionId: sid)
        s2.send("What were your two previous replies?")
        let resumed = await waitUntil { self.assistantTexts(s2) == ["one two"] }
        XCTAssertTrue(resumed, "\(s2.items)")
        XCTAssertTrue(storedUserTexts(sessionId: sid)[2].contains("claudeteam-role"))
        s2.stop()
    }

    func testResumeNotFoundOpensFreshSessionAndResends() async {
        let s = makeSession(sessionId: "missing-session")
        var ids: [String?] = []
        s.onSessionId = { ids.append($0) }
        s.send("Reply with exactly: hello")
        let ok = await waitUntil { self.assistantTexts(s) == ["hello"] && s.sessionId != nil }
        XCTAssertTrue(ok, "\(s.items)")
        XCTAssertTrue(s.items.contains { $0.kind == .info && $0.text.contains("new session") })
        XCTAssertTrue(ids.first == .some(nil), "\(ids)")
        XCTAssertNotNil(s.sessionId)
        XCTAssertNotEqual(s.sessionId, "missing-session")
        if let sid = s.sessionId {
            XCTAssertTrue(storedUserTexts(sessionId: sid).first?.contains("claudeteam-role") ?? false)
        }
        s.stop()
    }

    func testPermissionCardAllowRunsBash() async {
        let s = makeSession()
        s.send("Use Bash to echo")
        let asked = await waitUntil { s.items.contains { $0.kind == .permission } }
        XCTAssertTrue(asked, "\(s.items)")
        guard let ask = s.items.first(where: { $0.kind == .permission })?.permission else { return }
        XCTAssertEqual(ask.toolName, "Bash")
        XCTAssertEqual(ask.threadId, "orch:p1")
        broker.decide(ask.id, .allowOnce)
        let done = await waitUntil { self.assistantTexts(s) == ["ct-spike-42"] }
        XCTAssertTrue(done, "\(s.items)")
        XCTAssertEqual(s.items.first(where: { $0.kind == .permission })?.permissionOutcome, .allowed)
        s.stop()
    }

    func testDenyAndModelChange() async {
        let s = makeSession()
        var models: [String?] = []
        s.onModelChange = { models.append($0) }
        s.send("Use Bash to echo")
        let asked = await waitUntil { s.items.contains { $0.kind == .permission } }
        XCTAssertTrue(asked)
        if let ask = s.items.first(where: { $0.kind == .permission })?.permission { broker.decide(ask.id, .deny) }
        let denied = await waitUntil { self.assistantTexts(s) == ["denied"] && s.state == .idle }
        XCTAssertTrue(denied, "\(s.items)")

        s.changeModel("opus")
        XCTAssertEqual(s.model, "opus")
        XCTAssertEqual(models, ["opus"])
        XCTAssertEqual(s.state, .stopped)
        s.changeModel("opus")
        XCTAssertEqual(models, ["opus"])
        s.send("Reply with exactly: after")
        let after = await waitUntil { self.assistantTexts(s).last == "after" }
        XCTAssertTrue(after, "\(s.items)")
        s.stop()
    }
}
