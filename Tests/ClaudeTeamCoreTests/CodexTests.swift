import XCTest
@testable import ClaudeTeamCore

final class CodexTranslatorTests: XCTestCase {
    func testTurnMapsToStreamEvents() {
        var t = CodexTranslator(cwd: "/p", model: "gpt-x")
        var evs: [StreamEvent] = [t.threadReady(["thread": ["id": "th-1"], "model": "gpt-y"])]
        t.turnRequested()
        let notes: [(String, String)] = [
            ("turn/started", #"{"threadId":"th-1","turn":{"id":"tu-1","items":[],"status":"inProgress"}}"#),
            ("item/started", #"{"item":{"type":"commandExecution","id":"c1","command":"ls","cwd":"/p","status":"inProgress","commandActions":[]}}"#),
            ("item/completed", #"{"item":{"type":"commandExecution","id":"c1","command":"ls","cwd":"/p","status":"failed","commandActions":[],"aggregatedOutput":"x","exitCode":2}}"#),
            ("item/completed", #"{"item":{"type":"fileChange","id":"f1","changes":[{"path":"a.md","kind":{"type":"add"},"diff":""},{"path":"/abs/b.md","kind":{"type":"update","move_path":null},"diff":""}],"status":"completed"}}"#),
            ("item/completed", #"{"item":{"type":"reasoning","id":"r1","summary":["thinking"],"content":[]}}"#),
            ("item/agentMessage/delta", #"{"itemId":"m1","delta":"Do"}"#),
            ("item/agentMessage/delta", #"{"itemId":"m1","delta":"ne."}"#),
            ("item/completed", #"{"item":{"type":"agentMessage","id":"m1","text":"Done."}}"#),
            ("thread/tokenUsage/updated", #"{"tokenUsage":{"total":{"totalTokens":1050,"inputTokens":1000,"cachedInputTokens":600,"outputTokens":50,"reasoningOutputTokens":10},"last":{"totalTokens":0,"inputTokens":0,"cachedInputTokens":0,"outputTokens":0,"reasoningOutputTokens":0}}}"#),
            ("turn/completed", #"{"turn":{"id":"tu-1","items":[],"status":"completed","durationMs":12}}"#),
        ]
        for (m, p) in notes {
            if m == "turn/completed" { XCTAssertEqual(t.turnId, "tu-1") }
            evs += t.notification(method: m, params: JSONValue.parse(p)!)
        }

        guard case .systemInit(let info) = evs.first else { return XCTFail("\(evs)") }
        XCTAssertEqual(info.sessionId, "th-1")
        XCTAssertEqual(info.model, "gpt-y")

        let tools = evs.flatMap { ev -> [(String, JSONValue)] in
            guard case .assistant(let m) = ev else { return [] }
            return m.content.compactMap { if case .toolUse(_, let n, let i) = $0 { return (n, i) } else { return nil } }
        }
        XCTAssertEqual(tools.map { $0.0 }, ["Bash", "Write", "Edit"])
        XCTAssertEqual(tools[1].1["file_path"]?.stringValue, "/p/a.md")
        XCTAssertEqual(tools[2].1["file_path"]?.stringValue, "/abs/b.md")

        let errors = evs.compactMap { ev -> Bool? in
            guard case .user(let m) = ev, case .toolResult(_, _, let e) = m.content.first else { return nil }
            return e
        }
        XCTAssertEqual(errors, [true, false, false])

        var log = ChatLog()
        evs.forEach { log.apply($0) }
        XCTAssertEqual(log.items.first?.text, "Done.")

        guard case .result(let r) = evs.last else { return XCTFail("\(evs)") }
        XCTAssertTrue(r.isSuccess)
        XCTAssertEqual(r.text, "Done.")
        XCTAssertEqual(r.sessionId, "th-1")
        XCTAssertEqual(r.durationMs, 12)
        XCTAssertEqual(r.tokens.inputTokens, 400)
        XCTAssertEqual(r.tokens.cacheReadInputTokens, 600)
        XCTAssertEqual(r.tokens.outputTokens, 50)
        XCTAssertNil(t.turnId)
    }

    func testFailedAndInterruptedTurns() {
        var t = CodexTranslator(cwd: "/p", model: nil, threadId: "th-2")
        var log = ChatLog()
        t.turnRequested()
        _ = t.notification(method: "item/completed", params: JSONValue.parse(#"{"item":{"type":"agentMessage","id":"m1","text":"Trying"}}"#)!)
            .map { log.apply($0) }
        _ = t.notification(method: "turn/completed", params: JSONValue.parse(#"{"turn":{"id":"x","items":[],"status":"failed","error":{"message":"model unavailable"}}}"#)!)
            .map { log.apply($0) }
        XCTAssertEqual(log.items.map(\.kind), [.assistant, .error])
        XCTAssertEqual(log.items.last?.text, "model unavailable")

        t.turnRequested()
        guard case .result(let stopped) = t.notification(method: "turn/completed",
            params: JSONValue.parse(#"{"turn":{"id":"y","items":[],"status":"interrupted"}}"#)!).first else { return XCTFail() }
        XCTAssertEqual(stopped.subtype, "error_during_execution")
        XCTAssertEqual(stopped.text, "")
    }

    func testApprovalTool() {
        var t = CodexTranslator(cwd: "/p", model: nil)
        let cmd = t.approvalTool(method: "item/commandExecution/requestApproval", params: ["command": "rm -rf build"])
        XCTAssertEqual(cmd?.name, "Bash")
        XCTAssertEqual(cmd?.input["command"]?.stringValue, "rm -rf build")
        _ = t.notification(method: "item/started", params: JSONValue.parse(#"{"item":{"type":"fileChange","id":"f9","changes":[{"path":"in.md","kind":{"type":"update"},"diff":""},{"path":"/etc/hosts","kind":{"type":"update"},"diff":""}],"status":"inProgress"}}"#)!)
        let file = t.approvalTool(method: "item/fileChange/requestApproval", params: ["itemId": "f9"])
        XCTAssertEqual(file?.name, "Edit")
        // The file outside the project decides the card.
        XCTAssertEqual(file?.input["file_path"]?.stringValue, "/etc/hosts")
        XCTAssertNil(t.approvalTool(method: "item/tool/requestUserInput", params: [:]))
    }

    func testTokenText() {
        XCTAssertEqual(TokenUsage.format(950), "950")
        XCTAssertEqual(TokenUsage.format(12_345), "12.3k")
        XCTAssertEqual(TokenUsage.format(2_500_000), "2.5M")
        let codex = UsageTotals(costUSD: 0, tokens: TokenUsage(inputTokens: 400, outputTokens: 50, cacheReadInputTokens: 600), turns: 1)
        XCTAssertEqual(codex.costOrTokensText, "1.1k tokens")
        XCTAssertEqual(UsageTotals(costUSD: 0.5, tokens: codex.tokens, turns: 1).costOrTokensText, "$0.500")
    }

    func testTOMLString() {
        XCTAssertEqual(TOML.string("a \"b\"\n\\c"), #""a \"b\"\n\\c""#)
        XCTAssertEqual(TOML.array([]), "[]")
        XCTAssertEqual(TOML.array(["x"]), #"["x"]"#)
    }

    func testEngineParse() {
        XCTAssertEqual(ThreadEngine.parse("Codex"), .codex)
        XCTAssertEqual(ThreadEngine.parse("claude"), .claude)
        XCTAssertNil(ThreadEngine.parse(""))
        XCTAssertNil(ThreadEngine.parse("gemini"))
    }

    func testCodexAppServerConfig() {
        let ctx = LaunchContext(claudePath: "/bin/claude", mcpBinaryPath: "/app/claudeteam-mcp", socketPath: "/s.sock",
                                token: "tok", codexPath: "/bin/codex")
        let p = Project(id: "p1", name: "P", folder: "/proj")
        let t = ChatThread(id: "t1", projectId: "p1", title: "T", mode: .research, engine: .codex)
        let c = SessionFactory.codexChild(ctx, codexPath: "/bin/codex", project: p, thread: t, model: "gpt-x")
        XCTAssertEqual(c.engine, .codex)
        XCTAssertEqual(c.codexSandbox, "read-only")
        XCTAssertEqual(c.codexApprovalPolicy, "untrusted")
        let args = c.codexAppServerArguments()
        XCTAssertEqual(args.last, "app-server")
        XCTAssertTrue(args.contains(#"mcp_servers.claudeteam.env.CLAUDETEAM_THREAD_ID="t1""#))
        XCTAssertFalse(args.contains { $0.hasPrefix("sandbox_workspace_write") })
        let work = ChatThread(id: "t2", projectId: "p1", title: "W", mode: .code, engine: .codex)
        let w = SessionFactory.codexChild(ctx, codexPath: "/bin/codex", project: p, thread: work, model: nil)
        XCTAssertEqual(w.codexSandbox, "workspace-write")
        XCTAssertTrue(w.codexAppServerArguments().contains("sandbox_workspace_write.network_access=true"))
    }

    func testCodexTranscript() {
        let lines = [
            #"{"timestamp":"2026-12-10T05:00:00.000Z","type":"session_meta","payload":{"id":"x"}}"#,
            #"{"timestamp":"2026-12-10T05:00:01.000Z","type":"event_msg","payload":{"type":"user_message","message":"[now 2026-12-10 12:00 +07:00 Thu]\n<claudeteam-role>\nRole\n</claudeteam-role>\n\nDo it"}}"#,
            #"{"timestamp":"2026-12-10T05:00:02.000Z","type":"response_item","payload":{"type":"message","role":"assistant","content":[]}}"#,
            #"{"timestamp":"2026-12-10T05:00:03.000Z","type":"event_msg","payload":{"type":"agent_message","message":"Working"}}"#,
            #"{"timestamp":"2026-12-10T05:00:04.000Z","type":"event_msg","payload":{"type":"agent_message","message":"Done"}}"#,
        ]
        let entries = CodexTranscriptLoader.parse(data: Data(lines.joined(separator: "\n").utf8))
        XCTAssertEqual(entries.map(\.role), [.user, .assistant])
        XCTAssertEqual(RoleBlock.display(entries[0].text), "Do it")
        XCTAssertEqual(entries[1].text, "Working\n\nDone")
    }
}

final class CodexHostTests: XCTestCase {
    static let fixture = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Fixtures/fake_codex_app_server.py").path

    var home: URL!

    override func setUpWithError() throws {
        home = FileManager.default.temporaryDirectory.appendingPathComponent("ctx-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    }

    func makeHost(resume: String? = nil, approve: Bool = true) -> (CodexHost, Collector) {
        var c = SessionConfig(executable: "/usr/bin/env", cwd: home.path)
        c.engine = .codex
        c.launchPrefix = ["python3", Self.fixture]
        c.environment = ["HOME": home.path]
        c.resume = resume
        c.sessionId = "claude-preset-id-ignored"
        c.codexDeveloperInstructions = "be brief"
        let host = CodexHost(config: c)
        host.approvalHandler = { _, _ in approve }
        let col = Collector()
        host.onEvent = { col.add($0) }
        host.onStateChange = { col.add($0) }
        return (host, col)
    }

    func waitUntil(_ timeout: TimeInterval = 15, _ cond: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if cond() { return true }
            usleep(20_000)
        }
        return cond()
    }

    func testTurnsStreamAndKeepTheThread() throws {
        let (host, col) = makeHost()
        try host.start()
        // Sent before the thread is ready: goes out as the first turn.
        try host.send("say one")
        XCTAssertTrue(waitUntil { col.results.count == 1 }, "\(col.events)")
        XCTAssertNotNil(host.sessionId)
        XCTAssertNotEqual(host.sessionId, "claude-preset-id-ignored")
        XCTAssertTrue(col.events.contains { if case .streamDelta = $0 { return true } else { return false } })
        XCTAssertTrue(waitUntil { host.state == .idle })
        try host.send("history")
        XCTAssertTrue(waitUntil { col.results.count == 2 }, "\(col.events)")
        XCTAssertEqual(col.results.map(\.text), ["one", "say one"])
        XCTAssertEqual(col.results.first?.tokens.cacheReadInputTokens, 600)
        let start = try Data(contentsOf: home.appendingPathComponent("thread-start.json"))
        XCTAssertEqual(JSONValue.parse(start)?["developerInstructions"]?.stringValue, "be brief")
        host.stop(grace: 1)
        XCTAssertTrue(waitUntil { host.state == .stopped })
    }

    func testResumeAfterRestart() throws {
        let (first, col1) = makeHost()
        try first.start()
        try first.send("say hello")
        XCTAssertTrue(waitUntil { col1.results.count == 1 })
        let sid = try XCTUnwrap(first.sessionId)
        first.stop(grace: 1)
        XCTAssertTrue(waitUntil { first.state == .stopped })

        let (second, col2) = makeHost(resume: sid)
        try second.start()
        try second.send("history")
        XCTAssertTrue(waitUntil { col2.results.count == 1 }, "\(col2.events)")
        XCTAssertEqual(col2.results.first?.text, "say hello")
        XCTAssertEqual(second.sessionId, sid)
    }

    func testApprovalGoesToHandler() throws {
        let (host, col) = makeHost(approve: false)
        try host.start()
        try host.send("run")
        XCTAssertTrue(waitUntil { col.results.count == 1 }, "\(col.events)")
        XCTAssertEqual(col.results.first?.text, "ran:decline")
        var log = ChatLog()
        col.events.forEach { log.apply($0) }
        XCTAssertEqual(log.items.first?.toolCalls.first?.status, .error)
    }

    func testSteerAndInterrupt() throws {
        let (host, col) = makeHost()
        try host.start()
        try host.send("sleep")
        XCTAssertTrue(waitUntil { host.state == .busy })
        // Wait until the turn id is known (turn/started), then type into the running turn.
        usleep(500_000)
        try host.send("more")
        XCTAssertTrue(waitUntil { col.events.contains { if case .assistant(let m) = $0 { return m.text == "steered:more" } else { return false } } },
                      "\(col.events)")
        try host.interrupt()
        XCTAssertTrue(waitUntil { col.results.count == 1 }, "\(col.events)")
        XCTAssertEqual(col.results.first?.subtype, "error_during_execution")
        XCTAssertTrue(waitUntil { host.state == .idle })
    }

    func testFailedTurn() throws {
        let (host, col) = makeHost()
        try host.start()
        try host.send("fail")
        XCTAssertTrue(waitUntil { col.results.count == 1 }, "\(col.events)")
        XCTAssertEqual(col.results.first?.text, "model unavailable")
        XCTAssertTrue(waitUntil { host.state == .idle })
    }

    func testUnknownResumeFails() throws {
        let (host, col) = makeHost(resume: "missing-id")
        try host.start()
        try host.send("say hi")
        XCTAssertTrue(waitUntil { col.states.contains(.failed(.resumeNotFound(sessionId: "missing-id"))) }, "\(col.states)")
    }
}
