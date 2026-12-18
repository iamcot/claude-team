import XCTest
@testable import ClaudeTeamCore

@MainActor
final class ProjectMemoryTests: XCTestCase {
    var home: URL!

    override func setUp() async throws {
        home = FileManager.default.temporaryDirectory.appendingPathComponent("pm-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        if let home { try? FileManager.default.removeItem(at: home) }
    }

    func testMemoryToolsAndInstructions() throws {
        let m = ProjectMemory(projectId: "p1", home: home)
        guard case .success(let empty) = m.handle(method: "memory_read", params: [:]) else { return XCTFail() }
        XCTAssertEqual(empty["files"]?.arrayValue?.count, 0)
        guard case .success = m.handle(method: "memory_write", params: ["path": "decisions", "content": "use sonnet"]) else { return XCTFail() }
        XCTAssertEqual(m.list(), ["decisions.md"])
        guard case .success(let v) = m.handle(method: "memory_read", params: ["path": "decisions.md"]) else { return XCTFail() }
        XCTAssertEqual(v.stringValue, "use sonnet")
        guard case .failure = m.handle(method: "memory_write", params: ["path": "../escape", "content": "x"]) else { return XCTFail() }
        XCTAssertNil(m.handle(method: "spawn_thread", params: [:]))
        try m.setInstructions("Answer in Vietnamese.")
        let role = m.roleAddendum()
        XCTAssertTrue(role.contains("Answer in Vietnamese."))
        XCTAssertTrue(role.contains("decisions.md"))
    }

    func testDailyAppend() throws {
        let m = ProjectMemory(projectId: "p1", home: home)
        let tz = TimeZone(identifier: "Asia/Ho_Chi_Minh")!
        let date = ISO8601DateFormatter().date(from: "2026-12-07T16:30:00Z")!  // 23:30 local
        let url = try m.appendDaily("first", at: date, timeZone: tz)
        try m.appendDaily("second", at: date, timeZone: tz)
        XCTAssertEqual(url.lastPathComponent, "2026-12-07.md")
        let text = try String(contentsOf: url, encoding: .utf8)
        XCTAssertTrue(text.contains("## Handoff 23:30\n\nfirst"))
        XCTAssertTrue(text.contains("second"))
    }

    /// Handoff with the fake claude: above the threshold, the next message first gets a summary, then a new session
    /// receives [handoff] and the user's message.
    func testHandoffStartsFreshSession() async throws {
        let homePath = home.path
        let project = Project(id: "p1", name: "demo", folder: homePath)
        let s = ChatSession(threadId: ThreadIdentity.orchestrator(projectId: "p1"), sessionId: nil, model: nil, rolePrompt: "ROLE") { model in
            var c = SessionConfig(executable: "/usr/bin/env", cwd: project.folder)
            c.launchPrefix = ["python3", ChatSessionTests.fixture]
            c.environment = ["HOME": homePath]
            return c
        }
        let memory = ProjectMemory(projectId: "p1", home: home)
        let handoff = OrchestratorHandoff(session: s, memory: memory, role: { "ROLE 2" }, openThreads: { "- A (running)" })
        handoff.threshold = 500  // the fake reports 1000 input tokens per turn
        handoff.attach()

        s.send("Reply with exactly: one")
        let first = await waitUntil { s.sessionId != nil && !s.isBusy && s.lastAssistantText == "one" }
        XCTAssertTrue(first)
        let oldSession = s.sessionId
        XCTAssertTrue(handoff.isDue())

        s.send("Reply with exactly: two")
        let done = await waitUntil { !handoff.isHandingOff && s.lastAssistantText == "two" && !s.isBusy }
        XCTAssertTrue(done, "last: \(s.lastAssistantText)")
        XCTAssertNotNil(s.sessionId)
        XCTAssertNotEqual(s.sessionId, oldSession)
        XCTAssertTrue(s.items.contains { $0.kind == .handoff && $0.text.contains("- A (running)") })
        XCTAssertEqual(s.rolePrompt, "ROLE 2")
        let daily = try FileManager.default.contentsOfDirectory(atPath: memory.dailyDir.path)
        XCTAssertEqual(daily.count, 1)
        s.stop()
    }

    /// "New Conversation": the same handover on demand, below the threshold and without a user message to send after.
    func testStartNowHandsOverWithoutMessage() async throws {
        let homePath = home.path
        let project = Project(id: "p1", name: "demo", folder: homePath)
        let s = ChatSession(threadId: ThreadIdentity.orchestrator(projectId: "p1"), sessionId: nil, model: nil, rolePrompt: "ROLE") { model in
            var c = SessionConfig(executable: "/usr/bin/env", cwd: project.folder)
            c.launchPrefix = ["python3", ChatSessionTests.fixture]
            c.environment = ["HOME": homePath]
            return c
        }
        let memory = ProjectMemory(projectId: "p1", home: home)
        let handoff = OrchestratorHandoff(session: s, memory: memory, role: { "ROLE 2" }, openThreads: { "- A (running)" })
        handoff.attach()
        XCTAssertFalse(handoff.startNow(), "nothing to hand over before the first turn")

        s.send("Reply with exactly: one")
        let first = await waitUntil { s.sessionId != nil && !s.isBusy && s.lastAssistantText == "one" }
        XCTAssertTrue(first)
        let oldSession = s.sessionId
        XCTAssertFalse(handoff.isDue())
        XCTAssertTrue(handoff.startNow())
        XCTAssertFalse(handoff.startNow(), "already handing over")
        let done = await waitUntil { !handoff.isHandingOff && !s.isBusy && s.items.contains { $0.kind == .handoff } }
        XCTAssertTrue(done)
        XCTAssertNotEqual(s.sessionId, oldSession)
        XCTAssertEqual(s.rolePrompt, "ROLE 2")
        s.stop()
    }

    /// A turn with many tool calls: `result.usage` adds up every API call (1,755 here), but the context is only the
    /// last call's (~300). The handoff must look at the context, not the sum.
    func testHandoffIgnoresSummedTurnUsage() async throws {
        let homePath = home.path
        let project = Project(id: "p1", name: "demo", folder: homePath)
        let s = ChatSession(threadId: ThreadIdentity.orchestrator(projectId: "p1"), sessionId: nil, model: nil, rolePrompt: "ROLE") { model in
            var c = SessionConfig(executable: "/usr/bin/env", cwd: project.folder)
            c.launchPrefix = ["python3", ChatSessionTests.fixture]
            c.environment = ["HOME": homePath]
            return c
        }
        let memory = ProjectMemory(projectId: "p1", home: home)
        let handoff = OrchestratorHandoff(session: s, memory: memory, role: { "ROLE" }, openThreads: { "" })
        handoff.threshold = 1_000
        handoff.attach()

        s.send("TOOL LOOP. Reply with exactly: one")
        let first = await waitUntil { s.sessionId != nil && !s.isBusy && s.lastAssistantText == "one" }
        XCTAssertTrue(first)
        XCTAssertEqual(s.lastUsage?.totalInput, 1_755)
        XCTAssertEqual(s.contextTokens, 300)
        XCTAssertFalse(handoff.isDue())
        s.stop()
    }

    private func waitUntil(_ timeout: TimeInterval = 20, _ cond: () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if cond() { return true }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        return cond()
    }
}
