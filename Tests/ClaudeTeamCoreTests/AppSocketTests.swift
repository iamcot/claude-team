import XCTest
@testable import ClaudeTeamCore

final class AppSocketTests: XCTestCase {
    var dir: URL!
    var server: AppSocketServer!

    override func setUpWithError() throws {
        // Đường dẫn ngắn: sun_path tối đa 104 byte trên macOS.
        dir = URL(fileURLWithPath: "/tmp/ct-\(UUID().uuidString.prefix(8))", isDirectory: true)
        server = AppSocketServer(runDirectory: dir) { method, params, threadId in
            switch method {
            case "echo": return .success(["method": .string(method), "params": params, "thread": .string(threadId)])
            case "ping_app": return .success(.string("pong " + (params["note"]?.stringValue ?? "")))
            case "permission_prompt":
                return .success(["behavior": "allow", "updatedInput": params["input"] ?? .null])
            default: return .failure(AppSocketError("unknown_method"))
            }
        }
        try server.start()
    }

    override func tearDown() {
        server?.stop()
        try? FileManager.default.removeItem(at: dir)
    }

    func client(token: String? = nil, thread: String = "t1") -> AppSocketClient {
        AppSocketClient(socketPath: server.socketPath, token: token ?? server.token, threadId: thread, timeout: 10)
    }

    func testToolListIsStable() {
        // Cùng một danh sách, byte-ổn định, không phụ thuộc thread.
        let a = JSONValue.array(ClaudeTeamTools.all).compactString()
        let b = JSONValue.array(ClaudeTeamTools.all).compactString()
        XCTAssertEqual(a, b)
        XCTAssertFalse(a.contains("thread_id\":\"t"))
    }

    func testRoundTrip() throws {
        let r = try client().call("echo", params: ["a": 1])
        XCTAssertEqual(r["method"]?.stringValue, "echo")
        XCTAssertEqual(r["params"]?["a"]?.intValue, 1)
        XCTAssertEqual(r["thread"]?.stringValue, "t1")
    }

    func testBadToken() {
        XCTAssertThrowsError(try client(token: "sai").call("echo")) {
            XCTAssertEqual(($0 as? AppSocketError)?.message, "bad_token")
        }
    }

    func testDispatcherError() {
        XCTAssertThrowsError(try client().call("nope")) {
            XCTAssertEqual(($0 as? AppSocketError)?.message, "unknown_method")
        }
    }

    func testPermissions() throws {
        func mode(_ p: String) throws -> Int {
            (try FileManager.default.attributesOfItem(atPath: p)[.posixPermissions] as? NSNumber)?.intValue ?? -1
        }
        XCTAssertEqual(try mode(dir.path), 0o700)
        XCTAssertEqual(try mode(server.socketPath), 0o600)
        XCTAssertEqual(try mode(server.tokenPath), 0o600)
        XCTAssertEqual(try String(contentsOfFile: server.tokenPath, encoding: .utf8), server.token)
        XCTAssertEqual(server.token.count, 64)
    }

    func testRestartReplacesStaleSocket() throws {
        server.stop()
        // socket cũ còn sót (không có server) vẫn phải khởi động lại được
        FileManager.default.createFile(atPath: server.socketPath, contents: Data())
        try server.start()
        XCTAssertEqual(try client().call("ping_app", params: ["note": "x"]).stringValue, "pong x")
    }

    func testConcurrentCalls() throws {
        let group = DispatchGroup()
        let lock = NSLock()
        var ok = 0
        for i in 0..<20 {
            group.enter()
            DispatchQueue.global().async {
                if let r = try? self.client().call("ping_app", params: ["note": .string("\(i)")]),
                   r.stringValue == "pong \(i)" { lock.lock(); ok += 1; lock.unlock() }
                group.leave()
            }
        }
        group.wait()
        XCTAssertEqual(ok, 20)
    }

    // MARK: MCPServer trong tiến trình

    func send(_ mcp: MCPServer, _ json: String) -> JSONValue? {
        mcp.handle(line: json).flatMap { JSONValue.parse($0) }
    }

    func testMCPFlow() {
        let mcp = MCPServer(client: client())
        let initReply = send(mcp, #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-03-26"}}"#)
        XCTAssertEqual(initReply?["result"]?["protocolVersion"]?.stringValue, "2025-03-26")
        XCTAssertNotNil(initReply?["result"]?["capabilities"]?["tools"])
        XCTAssertNil(mcp.handle(line: #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#))

        let list = send(mcp, #"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#)
        let names = list?["result"]?["tools"]?.arrayValue?.compactMap { $0["name"]?.stringValue }
        XCTAssertEqual(names, ["ping_app", "permission_prompt", "spawn_thread", "list_threads", "message_thread",
                               "read_thread", "close_thread", "report", "jira_read", "jira_write", "memory_read", "memory_write",
                               "incident_open", "incident_update", "incident_step", "incident_hypothesis", "incident_read",
                               "browser", "terminal", "review_checks", "request_review", "wiki_read"])

        let call = send(mcp, #"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"ping_app","arguments":{"note":"hi"}}}"#)
        XCTAssertEqual(call?["result"]?["content"]?.arrayValue?.first?["text"]?.stringValue, "pong hi")
        XCTAssertNil(call?["result"]?["isError"])

        XCTAssertEqual(send(mcp, #"{"jsonrpc":"2.0","id":4,"method":"ping"}"#)?["result"], [:])
        XCTAssertEqual(send(mcp, #"{"jsonrpc":"2.0","id":5,"method":"xyz"}"#)?["error"]?["code"]?.intValue, -32601)
    }

    func testMCPPermissionPromptReturnsJSONText() throws {
        let mcp = MCPServer(client: client())
        let call = send(mcp, #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"permission_prompt","arguments":{"tool_name":"Bash","input":{"command":"ls"}}}}"#)
        let text = try XCTUnwrap(call?["result"]?["content"]?.arrayValue?.first?["text"]?.stringValue)
        let inner = JSONValue.parse(text)
        XCTAssertEqual(inner?["behavior"]?.stringValue, "allow")
        XCTAssertEqual(inner?["updatedInput"]?["command"]?.stringValue, "ls")
    }

    func testMCPAppErrorIsToolError() {
        let mcp = MCPServer(client: client())
        let call = send(mcp, #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"nope","arguments":{}}}"#)
        XCTAssertEqual(call?["result"]?["isError"]?.boolValue, true)
        XCTAssertTrue(call?["result"]?["content"]?.arrayValue?.first?["text"]?.stringValue?.contains("unknown_method") == true)
    }

    func testMCPAppDownStillListsToolsAndSurvives() {
        let dead = AppSocketClient(socketPath: "/tmp/ct-khong-co.sock", token: "x")
        let mcp = MCPServer(client: dead)
        XCTAssertEqual(send(mcp, #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}"#)?["result"]?["serverInfo"]?["name"]?.stringValue, "claudeteam")
        XCTAssertEqual(send(mcp, #"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#)?["result"]?["tools"]?.arrayValue?.count, ClaudeTeamTools.all.count)
        let call = send(mcp, #"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"x"}}"#)
        XCTAssertEqual(call?["result"]?["isError"]?.boolValue, true)
    }

    // MARK: Chạy binary thật

    func testMCPBinaryEndToEnd() throws {
        let bundleDir = Bundle(for: AppSocketTests.self).bundleURL.deletingLastPathComponent()
        let bin = bundleDir.appendingPathComponent("claudeteam-mcp")
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: bin.path), "không thấy \(bin.path)")

        let p = Process()
        p.executableURL = bin
        p.environment = ["CLAUDETEAM_SOCK": server.socketPath, "CLAUDETEAM_TOKEN": server.token,
                         "CLAUDETEAM_THREAD_ID": "t9", "PATH": "/usr/bin:/bin"]
        let inPipe = Pipe(), outPipe = Pipe()
        p.standardInput = inPipe; p.standardOutput = outPipe
        try p.run()
        let lines = [
            #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}"#,
            #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#,
            #"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#,
            #"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"echo","arguments":{"k":"v"}}}"#,
        ]
        inPipe.fileHandleForWriting.write(Data((lines.joined(separator: "\n") + "\n").utf8))
        try inPipe.fileHandleForWriting.close()
        let data = outPipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        let replies = String(decoding: data, as: UTF8.self).split(separator: "\n").compactMap { JSONValue.parse(String($0)) }
        XCTAssertEqual(replies.count, 3)  // notification không có trả lời
        XCTAssertEqual(replies[1]["result"]?["tools"]?.arrayValue?.count, ClaudeTeamTools.all.count)
        let text = replies[2]["result"]?["content"]?.arrayValue?.first?["text"]?.stringValue ?? ""
        XCTAssertEqual(JSONValue.parse(text)?["thread"]?.stringValue, "t9")
        XCTAssertEqual(JSONValue.parse(text)?["params"]?["k"]?.stringValue, "v")
    }
}
