import XCTest
@testable import ClaudeTeamCore

final class CodexTranslatorTests: XCTestCase {
    func testTurnMapsToStreamEvents() {
        var t = CodexTranslator(cwd: "/p", model: "gpt-x")
        var evs: [StreamEvent] = []
        for line in [
            #"{"type":"thread.started","thread_id":"th-1"}"#,
            #"{"type":"turn.started"}"#,
            #"{"type":"item.started","item":{"id":"c1","type":"command_execution","command":"ls","aggregated_output":"","exit_code":null,"status":"in_progress"}}"#,
            #"{"type":"item.completed","item":{"id":"c1","type":"command_execution","command":"ls","aggregated_output":"x","exit_code":2,"status":"failed"}}"#,
            #"{"type":"item.completed","item":{"id":"f1","type":"file_change","changes":[{"path":"a.md","kind":"add"},{"path":"/abs/b.md","kind":"update"}],"status":"completed"}}"#,
            #"{"type":"item.completed","item":{"id":"r1","type":"reasoning","text":"thinking"}}"#,
            #"{"type":"item.completed","item":{"id":"m1","type":"agent_message","text":"Done."}}"#,
            #"{"type":"turn.completed","usage":{"input_tokens":1000,"cached_input_tokens":600,"output_tokens":50,"reasoning_output_tokens":10}}"#,
        ] { evs += t.translate(line: line) }

        guard case .systemInit(let info) = evs.first else { return XCTFail("\(evs)") }
        XCTAssertEqual(info.sessionId, "th-1")
        XCTAssertEqual(info.model, "gpt-x")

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

        guard case .result(let r) = evs.last else { return XCTFail("\(evs)") }
        XCTAssertTrue(r.isSuccess)
        XCTAssertEqual(r.text, "Done.")
        XCTAssertEqual(r.sessionId, "th-1")
        XCTAssertEqual(r.tokens.inputTokens, 400)
        XCTAssertEqual(r.tokens.cacheReadInputTokens, 600)
        XCTAssertEqual(r.tokens.outputTokens, 50)
        XCTAssertTrue(t.turnEnded)
    }

    func testFailedTurnAndChatLog() {
        var t = CodexTranslator(cwd: "/p", model: nil)
        var log = ChatLog()
        for line in [
            #"{"type":"thread.started","thread_id":"th-2"}"#,
            #"{"type":"item.completed","item":{"id":"m1","type":"agent_message","text":"Trying"}}"#,
            #"{"type":"turn.failed","error":{"message":"model unavailable"}}"#,
        ] { t.translate(line: line).forEach { log.apply($0) } }
        XCTAssertEqual(log.items.map(\.kind), [.assistant, .error])
        XCTAssertEqual(log.items.last?.text, "model unavailable")
    }

    func testSyntheticEnd() {
        let t = CodexTranslator(cwd: "/p", model: nil, threadId: "th-3")
        guard case .result(let stopped) = t.syntheticEnd(interrupted: true, exitCode: 130, stderrTail: "") else { return XCTFail() }
        XCTAssertEqual(stopped.subtype, "error_during_execution")
        XCTAssertEqual(stopped.text, "")
        guard case .result(let crashed) = t.syntheticEnd(interrupted: false, exitCode: 1, stderrTail: "boom") else { return XCTFail() }
        XCTAssertTrue(crashed.isError)
        XCTAssertTrue(crashed.text.contains("boom"))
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

    func testCodexArguments() {
        let ctx = LaunchContext(claudePath: "/bin/claude", mcpBinaryPath: "/app/claudeteam-mcp", socketPath: "/s.sock",
                                token: "tok", codexPath: "/bin/codex")
        let p = Project(id: "p1", name: "P", folder: "/proj")
        let t = ChatThread(id: "t1", projectId: "p1", title: "T", mode: .research, engine: .codex)
        let c = SessionFactory.codexChild(ctx, codexPath: "/bin/codex", project: p, thread: t, model: "gpt-x")
        XCTAssertEqual(c.engine, .codex)
        let fresh = c.codexArguments(resume: nil)
        XCTAssertEqual(Array(fresh.prefix(2)), ["exec", "--json"])
        XCTAssertEqual(fresh.last, "-")
        XCTAssertFalse(fresh.contains("resume"))
        XCTAssertTrue(fresh.contains("read-only"))
        XCTAssertTrue(fresh.contains(#"mcp_servers.claudeteam.env.CLAUDETEAM_THREAD_ID="t1""#))
        XCTAssertTrue(fresh.contains(#"approval_policy="never""#))
        let resumed = c.codexArguments(resume: "th-9")
        XCTAssertEqual(Array(resumed.suffix(3)), ["resume", "th-9", "-"])
        // Every global flag precedes the subcommand.
        XCTAssertLessThan(resumed.firstIndex(of: "--sandbox")!, resumed.firstIndex(of: "resume")!)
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
        .appendingPathComponent("Fixtures/fake_codex.py").path

    var home: URL!

    override func setUpWithError() throws {
        home = FileManager.default.temporaryDirectory.appendingPathComponent("ctx-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    }

    func makeHost(resume: String? = nil) -> (CodexHost, Collector) {
        var c = SessionConfig(executable: "/usr/bin/env", cwd: home.path)
        c.engine = .codex
        c.launchPrefix = ["python3", Self.fixture]
        c.environment = ["HOME": home.path]
        c.resume = resume
        c.sessionId = "claude-preset-id-ignored"
        let host = CodexHost(config: c)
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

    func testTurnsResumeTheSameThread() throws {
        let (host, col) = makeHost()
        XCTAssertNil(host.sessionId)
        try host.start()
        XCTAssertEqual(host.state, .idle)
        try host.send("say one")
        // Queued while busy, runs as the next turn (resumes the thread).
        try host.send("history")
        XCTAssertTrue(waitUntil { col.results.count == 2 }, "\(col.events)")
        XCTAssertEqual(col.results.map(\.text), ["one", "say one"])
        XCTAssertNotNil(host.sessionId)
        XCTAssertEqual(Set(col.results.compactMap(\.sessionId)).count, 1)
        XCTAssertTrue(waitUntil { host.state == .idle })
    }

    func testToolItemsAndFailure() throws {
        let (host, col) = makeHost()
        try host.start()
        try host.send("run")
        XCTAssertTrue(waitUntil { col.results.count == 1 }, "\(col.events)")
        var log = ChatLog()
        col.events.forEach { log.apply($0) }
        XCTAssertEqual(log.items.first?.toolCalls.map(\.name), ["Bash", "Write"])
        try host.send("fail")
        XCTAssertTrue(waitUntil { col.results.count == 2 }, "\(col.events)")
        XCTAssertEqual(col.results.last?.text, "model unavailable")
        XCTAssertTrue(waitUntil { host.state == .idle })
    }

    func testInterrupt() throws {
        let (host, col) = makeHost()
        try host.start()
        try host.send("sleep")
        XCTAssertTrue(waitUntil { col.events.contains { if case .systemInit = $0 { return true } else { return false } } })
        try host.interrupt()
        XCTAssertTrue(waitUntil { col.results.count == 1 }, "\(col.events)")
        XCTAssertEqual(col.results.first?.subtype, "error_during_execution")
        XCTAssertTrue(waitUntil { host.state == .idle })
    }

    func testUnknownResumeFails() throws {
        let (host, col) = makeHost(resume: "missing-id")
        try host.start()
        try host.send("say hi")
        XCTAssertTrue(waitUntil { col.states.contains(.failed(.resumeNotFound(sessionId: "missing-id"))) }, "\(col.states)")
    }
}
