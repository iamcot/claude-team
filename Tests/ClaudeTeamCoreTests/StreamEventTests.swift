import XCTest
@testable import ClaudeTeamCore

final class StreamEventTests: XCTestCase {
    func testInit() throws {
        let line = #"{"type":"system","subtype":"init","cwd":"/tmp/x","session_id":"s1","tools":["Bash","mcp__claudeteam__ping_app"],"mcp_servers":[{"name":"claudeteam","status":"connected","source":"dynamic"}],"model":"claude-opus-5-5","permissionMode":"default","claude_code_version":"2.1.337","capabilities":["interrupt_receipt_v1"],"unknown_field":{"a":1}}"#
        guard case .systemInit(let i) = try XCTUnwrap(StreamEvent.parse(line: line)) else { return XCTFail() }
        XCTAssertEqual(i.sessionId, "s1")
        XCTAssertEqual(i.tools, ["Bash", "mcp__claudeteam__ping_app"])
        XCTAssertEqual(i.mcpServers, [MCPServerStatus(name: "claudeteam", status: "connected")])
        XCTAssertEqual(i.claudeCodeVersion, "2.1.337")
        XCTAssertEqual(i.capabilities, ["interrupt_receipt_v1"])
    }

    func testAssistantWithToolUse() throws {
        let line = #"{"type":"assistant","session_id":"s1","parent_tool_use_id":null,"message":{"id":"m1","model":"claude-opus-5-5","role":"assistant","content":[{"type":"text","text":"Đang chạy "},{"type":"tool_use","id":"t1","name":"Bash","input":{"command":"ls"}}]}}"#
        guard case .assistant(let m) = try XCTUnwrap(StreamEvent.parse(line: line)) else { return XCTFail() }
        XCTAssertEqual(m.text, "Đang chạy ")
        XCTAssertNil(m.parentToolUseId)
        XCTAssertEqual(m.content.last, ContentBlock.toolUse(id: "t1", name: "Bash", input: ["command": "ls"]))
    }

    func testUserToolResultArray() throws {
        let line = #"{"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"t1","is_error":true,"content":[{"type":"text","text":"a"},{"type":"text","text":"b"}]}]}}"#
        guard case .user(let m) = try XCTUnwrap(StreamEvent.parse(line: line)) else { return XCTFail() }
        XCTAssertEqual(m.content, [ContentBlock.toolResult(toolUseId: "t1", content: "a\nb", isError: true)])
    }

    func testUserStringContent() throws {
        let line = #"{"type":"user","message":{"role":"user","content":"xin chào"}}"#
        guard case .user(let m) = try XCTUnwrap(StreamEvent.parse(line: line)) else { return XCTFail() }
        XCTAssertEqual(m.text, "xin chào")
    }

    func testStreamDelta() throws {
        let line = #"{"type":"stream_event","event":{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"po"}},"parent_tool_use_id":null}"#
        XCTAssertEqual(StreamEvent.parse(line: line), StreamEvent.streamDelta(text: "po", parentToolUseId: nil))
    }

    func testResultWithCacheUsage() throws {
        let line = #"{"type":"result","subtype":"success","is_error":false,"result":"pong","session_id":"s1","total_cost_usd":0.012,"duration_ms":1500,"num_turns":1,"usage":{"input_tokens":20,"output_tokens":3,"cache_read_input_tokens":15000,"cache_creation_input_tokens":980,"cache_creation":{"ephemeral_1h_input_tokens":980,"ephemeral_5m_input_tokens":0}}}"#
        guard case .result(let r) = try XCTUnwrap(StreamEvent.parse(line: line)) else { return XCTFail() }
        XCTAssertTrue(r.isSuccess)
        XCTAssertEqual(r.text, "pong")
        XCTAssertEqual(r.totalCostUSD, 0.012)
        XCTAssertEqual(r.tokens.cacheReadInputTokens, 15000)
        XCTAssertEqual(r.tokens.cacheCreation1h, 980)
        XCTAssertEqual(r.tokens.totalInput, 16000)
        XCTAssertEqual(try XCTUnwrap(r.tokens.cacheHitRatio), 15000.0 / 16000.0, accuracy: 1e-9)
    }

    func testSuccessButIsError() throws {
        let line = #"{"type":"result","subtype":"success","is_error":true,"result":"Not logged in · Please run /login"}"#
        guard case .result(let r) = try XCTUnwrap(StreamEvent.parse(line: line)) else { return XCTFail() }
        XCTAssertFalse(r.isSuccess)
    }

    func testApiRetry() throws {
        let line = #"{"type":"system","subtype":"api_retry","attempt":2,"max_retries":10,"retry_delay_ms":4000,"error_status":null,"error":"overloaded"}"#
        XCTAssertEqual(StreamEvent.parse(line: line),
                       StreamEvent.apiRetry(APIRetry(attempt: 2, maxRetries: 10, retryDelayMs: 4000, errorStatus: nil, error: "overloaded")))
    }

    func testControlResponse() throws {
        let line = #"{"type":"control_response","response":{"subtype":"success","request_id":"r1"}}"#
        XCTAssertEqual(StreamEvent.parse(line: line), StreamEvent.controlResponse(requestId: "r1", subtype: "success", error: nil))
    }

    func testUnknownAndInvalid() {
        guard case .other(let t, _, _)? = StreamEvent.parse(line: #"{"type":"active_goal","value":null}"#) else { return XCTFail() }
        XCTAssertEqual(t, "active_goal")
        XCTAssertNil(StreamEvent.parse(line: "not json"))
        XCTAssertNil(StreamEvent.parse(line: "   "))
        XCTAssertNil(StreamEvent.parse(line: "[1,2]"))
    }

    func testTokenUsageSum() {
        let a = TokenUsage(inputTokens: 1, cacheReadInputTokens: 2)
        let b = TokenUsage(inputTokens: 3, cacheCreationInputTokens: 4)
        XCTAssertEqual((a + b).totalInput, 10)
        XCTAssertNil(TokenUsage().cacheHitRatio)
    }
}

final class NowStampAndConfigTests: XCTestCase {
    func testNowStamp() throws {
        let tz = try XCTUnwrap(TimeZone(identifier: "Asia/Ho_Chi_Minh"))
        let date = Date(timeIntervalSince1970: 1_796_647_980) // 2026-12-07T12:53:00Z
        XCTAssertEqual(NowStamp.make(date, timeZone: tz), "[now 2026-12-07T19:53:00+07:00 Mon Asia/Ho_Chi_Minh]")
        let text = NowStamp.prefix("xin chào\ndòng 2", date: date, timeZone: tz)
        XCTAssertEqual(NowStamp.strip(text), "xin chào\ndòng 2")
        XCTAssertEqual(NowStamp.strip("[not a stamp] x"), "[not a stamp] x")
        XCTAssertEqual(NowStamp.strip("bình thường"), "bình thường")
    }

    func testArguments() {
        var c = SessionConfig(executable: "/usr/local/bin/claude", cwd: "/tmp")
        c.model = "opus"
        c.mcpConfig = "{}"
        c.permissionPromptTool = "mcp__claudeteam__permission_prompt"
        c.allowedTools = ["Read", "Grep"]
        c.appendSystemPrompt = "shared"
        let a = c.arguments()
        XCTAssertEqual(Array(a.prefix(6)), ["-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose"])
        XCTAssertFalse(a.contains("--bare"))
        XCTAssertTrue(a.contains("--strict-mcp-config"))
        XCTAssertTrue(a.contains("--exclude-dynamic-system-prompt-sections"))
        XCTAssertEqual(a[a.firstIndex(of: "--allowedTools")! + 1], "Read,Grep")
        XCTAssertFalse(a.contains("--resume"))

        c.resume = "abc"
        c.sessionId = "ignored"
        let b = c.arguments()
        XCTAssertEqual(b[b.firstIndex(of: "--resume")! + 1], "abc")
        XCTAssertFalse(b.contains("--session-id"))
    }

    func testEnvironment() {
        var c = SessionConfig(executable: "/opt/x/bin/claude", cwd: "/tmp")
        c.environment = ["FOO": "1"]
        let env = c.processEnvironment(base: ["PATH": "/usr/bin:/bin", "HOME": "/h"])
        XCTAssertEqual(env["ENABLE_TOOL_SEARCH"], "false")
        XCTAssertEqual(env["CLAUDE_CODE_PROMPT_CACHE_TTL"], "1h")
        XCTAssertEqual(env["FOO"], "1")
        XCTAssertEqual(env["HOME"], "/h")
        XCTAssertTrue(env["PATH"]!.split(separator: ":").contains("/opt/x/bin"))
    }

    func testLocator() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let bin = home.appendingPathComponent(".local/bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let exe = bin.appendingPathComponent("claude")
        try "#!/bin/sh\n".write(to: exe, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: exe.path)
        XCTAssertEqual(ClaudeLocator.find(setting: nil, home: home.path), exe.path)
        XCTAssertEqual(ClaudeLocator.find(setting: exe.path, home: "/nonexistent"), exe.path)
        XCTAssertNotEqual(ClaudeLocator.find(setting: "/nope", home: "/nonexistent"), "/nope")
    }

    func testUserMessageLineIsOneLine() {
        let line = SessionHost.userMessageLine("a\nb \"c\"")
        XCTAssertFalse(line.contains("\n"))
        let v = JSONValue.parse(line)
        XCTAssertEqual(v?["message"]?["content"]?.stringValue, "a\nb \"c\"")
        XCTAssertEqual(v?["type"]?.stringValue, "user")
    }
}
