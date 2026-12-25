import XCTest
@testable import ClaudeTeamCore

final class WikiTests: XCTestCase {
    static let hits = #"{"schema_version":1,"ok":true,"data":{"hits":[{"uri":"https://graph.example/shop/process/OrderToCashA1","label":"Order to Cash","identifier":"A1","unique_name":"Order to Cash (A1)","source_label":"Process Library","stereotype_label":"01.02 Process","domain_label":"Shop - Processes","type_label":"Process"},{"uri":"https://graph.example/shop/object/42","label":"ORDER","identifier":"(42)","unique_name":"(42)","stereotype_label":"02.01 Object","type_label":"Object"}],"offset":0,"count":2}}"#
    static let empty = #"{"schema_version":1,"ok":true,"data":{"hits":[],"offset":0,"count":0}}"#
    static let uri = "https://graph.example/shop/process/OrderToCashA1"
    static let page = "https://kb.example/tools/search/detail?uri=https%3A%2F%2Fgraph.example%2Fshop%2Fprocess%2FOrderToCashA1"
    static let targets = "[Resource link: Open in the wiki: \(uri)] \(page) (Entity page. Page has not been fetched.)\n"
        + #"{"schema_version":1,"ok":true,"data":{"targets":[],"entity_links":[{"subjecturi":"\#(uri)","url":"\#(page)"}]}}"#

    var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("ct-wiki-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        WikiConfig(name: "kb", url: "https://mcp.kb.example/").save()
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: dir)
        UserDefaults.standard.removeObject(forKey: WikiConfig.nameKey)
        UserDefaults.standard.removeObject(forKey: WikiConfig.urlKey)
    }

    /// A shell script in the place of `claude`.
    private func fakeClaude(_ script: String) throws -> String {
        let f = dir.appendingPathComponent("claude")
        try ("#!/bin/sh\n" + script).write(to: f, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: f.path)
        return f.path
    }

    private func cli(_ script: String) throws -> WikiCLI { WikiCLI(claudePath: try fakeClaude(script), folder: dir.path) }

    // MARK: Results

    func testSearchPage() throws {
        let p = try WikiParser.page(Self.hits)
        XCTAssertEqual(p.items.count, 2)
        XCTAssertEqual(p.received, 2)
        XCTAssertFalse(p.unreadable)
        let i = p.items[0]
        XCTAssertEqual([i.label, i.identifier, i.type, i.stereotype, i.source, i.domain],
                       ["Order to Cash", "A1", "Process", "01.02 Process", "Process Library", "Shop - Processes"])
        XCTAssertEqual(i.webURL?.absoluteString, Self.page)
        XCTAssertNil(p.items[1].source)
    }

    func testEmptyErrorAndUnreadable() throws {
        let e = try WikiParser.page(Self.empty)
        XCTAssertTrue(e.items.isEmpty)
        XCTAssertFalse(e.unreadable)
        XCTAssertTrue(try WikiParser.page("something else").unreadable)
        XCTAssertThrowsError(try WikiParser.page(#"{"schema_version":1,"ok":false,"error":{"message":"bad filter"}}"#)) {
            XCTAssertEqual($0 as? WikiError, .server("bad filter"))
        }
    }

    func testHTMLIsNeverKept() {
        let i = WikiParser.item(["uri": "u", "label": "<b>A</b> &amp; B<script>alert(1)</script>", "note": "<ul><li>one</li><li>two</li></ul>", "less": "a < b"])
        XCTAssertEqual(i?.label, "A & B")
        XCTAssertEqual(i?.extra["note"], "one two")
        XCTAssertEqual(i?.extra["less"], "a < b")
    }

    /// Content as a list of texts and as one string; linked entries first, a new question starts over.
    func testSources() throws {
        func line(_ v: JSONValue) -> String { v.compactString() }
        func use(_ id: String, _ name: String) -> String {
            line(["type": "assistant", "message": ["content": [["type": "tool_use", "id": .string(id), "name": .string(name), "input": [:]]]]])
        }
        func result(_ id: String, _ content: JSONValue) -> String {
            line(["type": "user", "message": ["content": [["type": "tool_result", "tool_use_id": .string(id), "content": content]]]])
        }
        let question = line(["type": "user", "message": ["role": "user", "content": "What is it?"]])
        let parts = Self.targets.components(separatedBy: "\n").map { JSONValue.object(["type": "text", "text": .string($0)]) }
        let lines = [question, use("a", "mcp__kb__kb_kg_search"), result("a", .string(Self.hits))]
        XCTAssertEqual(WikiSources(transcript: Data(lines.joined(separator: "\n").utf8)).items.count, 2)
        let more = lines + [use("b", "mcp__kb__kb_kg_display_targets"), result("b", .array(parts))]
        let linked = WikiSources(transcript: Data(more.joined(separator: "\n").utf8)).items
        XCTAssertEqual(linked.map(\.label), ["Order to Cash"])
        XCTAssertEqual(linked[0].page?.absoluteString, Self.page)
        XCTAssertTrue(WikiSources(transcript: Data((more + [question]).joined(separator: "\n").utf8)).items.isEmpty)
    }

    // MARK: claude mcp

    func testServerFromSettings() async throws {
        XCTAssertEqual(WikiConfig(name: " --my wiki/../x ").name, "mywikix")
        XCTAssertEqual(WikiConfig.current.siteHost, "kb.example")
        XCTAssertEqual(WikiTools.search, "mcp__kb__kb_kg_search")
        XCTAssertEqual(WikiCLI.serverURL("kb:\n  Status: ok\n  URL: https://mcp.kb.example/\n"), "https://mcp.kb.example/")
        XCTAssertNil(WikiCLI.serverURL("No MCP server named kb"))
        WikiConfig(name: "").save()
        let r = try await cli("exit 1").status()
        XCTAssertEqual(r.status, .noServer)
        XCTAssertEqual(WikiSkill.commands, ["/wiki"])
        XCTAssertNil(WikiParser.item(["uri": "u"])?.webURL)
        XCTAssertNil(WikiTools.label("mcp____kg_search"))
    }

    func testStatus() {
        func out(_ status: String) -> String { "kb:\n  Scope: User config\n  Status: \(status)\n  Type: http\n  URL: https://mcp.kb.example/\n" }
        XCTAssertEqual(WikiCLI.parseStatus(out("✔ Connected")), .connected)
        XCTAssertEqual(WikiCLI.parseStatus(out("! Needs authentication")), .needsSignIn)
        XCTAssertEqual(WikiCLI.parseStatus(out("× Failed to connect\n  Issue: HTTP 401")), .needsSignIn)
        XCTAssertEqual(WikiCLI.parseStatus(out("× Failed to connect\n  Issue: host not found")), .failed("host not found"))
        XCTAssertEqual(WikiCLI.parseStatus("No MCP server named \"kb\". Run `claude mcp add` to add one."), .notSetUp)
        XCTAssertEqual(WikiCLI.parseStatus("boom"), .failed("boom"))
    }

    /// `claude mcp login` needs a terminal; its page is passed on, and is not in the error text.
    func testSignInRunsInATerminal() async throws {
        let c = try cli("""
        test -t 0 && test -t 1 || { echo "this isn't an interactive terminal"; exit 1; }
        printf 'visit:\\n  \\033]8;;https://kb.example/authorize?state=SECRET\\007link\\033]8;;\\007\\n'
        sleep 0.3
        test "$1 $2 $3" = "mcp login kb" && test ! -e fail && exit 0
        echo "Denied. https://kb.example/authorize?state=SECRET"; exit 1
        """)
        let seen = Box()
        try await c.signIn { seen.set($0.absoluteString) }
        XCTAssertEqual(seen.value, "https://kb.example/authorize?state=SECRET")
        try Data().write(to: dir.appendingPathComponent("fail"))
        do {
            try await c.signIn { _ in }
            XCTFail("should fail")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("Denied."))
            XCTAssertFalse(error.localizedDescription.contains("SECRET"))
        }
    }

    func testCancelStopsTheSignIn() async throws {
        let c = try cli("echo $$ > pid; exec sleep 30")
        let t = Task { try await c.signIn { _ in } }
        let pidFile = dir.appendingPathComponent("pid")
        var pid: Int32?
        for _ in 0..<100 where pid == nil {
            try await Task.sleep(nanoseconds: 50_000_000)
            pid = (try? String(contentsOf: pidFile, encoding: .utf8)).flatMap { Int32($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
        }
        t.cancel()
        do { try await t.value; XCTFail("should be cancelled") } catch { XCTAssertTrue(error is CancellationError) }
        XCTAssertNotEqual(kill(try XCTUnwrap(pid), 0), 0)
    }

    // MARK: Sessions

    func testSessionsOnlyRead() {
        for c in [SessionFactory.wiki(claudePath: "/bin/claude", conversationId: "wiki:1", folder: "/tmp", model: nil),
                  SessionFactory.wikiSearch(claudePath: "/bin/claude", folder: "/tmp")] {
            let a = c.arguments()
            func value(_ flag: String) -> String? { a.firstIndex(of: flag).map { a[$0 + 1] } }
            XCTAssertFalse(value("--allowedTools")!.contains("sandbox"))
            XCTAssertTrue(value("--allowedTools")!.split(separator: ",").allSatisfy { $0.hasPrefix("mcp__kb__") })
            XCTAssertTrue(value("--disallowedTools")!.contains("mcp__kb__kb_sandbox_*"))
            XCTAssertEqual(value("--tools"), "")
            XCTAssertEqual(value("--permission-mode"), "default")
            XCTAssertNotNil(value("--max-turns"))
            XCTAssertFalse(a.contains("--strict-mcp-config"))
            XCTAssertTrue(ProcessRegistry.signatures.contains { $0.allSatisfy { s in a.contains { $0.contains(s) } } })
        }
    }

    private func searchConfig(_ lines: [String]) throws -> SessionConfig {
        try lines.joined(separator: "\n").write(to: dir.appendingPathComponent("out"), atomically: true, encoding: .utf8)
        return SessionFactory.wikiSearch(claudePath: try fakeClaude("read q; echo \"$q\" > asked; cat out; echo; exec sleep 20"), folder: dir.path)
    }

    func testSearchTakesTheRawResult() async throws {
        let call: JSONValue = ["type": "assistant", "message": ["content": [["type": "tool_use", "id": "t", "name": "mcp__kb__kb_kg_search", "input": [:]]]]]
        let result: JSONValue = ["type": "user", "message": ["content": [["type": "tool_result", "tool_use_id": "t", "content": .string(Self.hits)]]]]
        let c = try searchConfig([#"{"type":"system","subtype":"init","mcp_servers":[{"name":"kb","status":"connected"}]}"#,
                                  call.compactString(), result.compactString()])
        let p = try await WikiSearch.run(c, query: "say \"hi\"", offset: 20, timeout: 10)
        XCTAssertEqual(p.items.count, 2)
        let asked = try String(contentsOf: dir.appendingPathComponent("asked"), encoding: .utf8)
        XCTAssertTrue(asked.contains("20"))
    }

    /// The server locks its tools until `kb_new_session`: a refused call is not the end when a later one works.
    func testSearchAfterARefusedCall() async throws {
        let locked = "This tool is locked: call kb_new_session first, then pass the returned session_id on every tool call."
        func call(_ id: String) -> String {
            #"{"type":"assistant","message":{"content":[{"type":"tool_use","id":"\#(id)","name":"mcp__kb__kb_kg_search","input":{}}]}}"#
        }
        func result(_ id: String, _ text: String, error: Bool) -> String {
            let v: JSONValue = ["type": "user", "message": ["content": [["type": "tool_result", "tool_use_id": .string(id), "content": .string(text), "is_error": .bool(error)]]]]
            return v.compactString()
        }
        let refused = [call("a"), result("a", locked, error: true)]
        let good = try await WikiSearch.run(try searchConfig(refused + [call("b"), result("b", Self.hits, error: false)]), query: "x", timeout: 10)
        XCTAssertEqual(good.items.count, 2)
        let end = #"{"type":"result","subtype":"success","is_error":false,"result":"done"}"#
        do { _ = try await WikiSearch.run(try searchConfig(refused + [end]), query: "x", timeout: 10); XCTFail("should fail") } catch {
            XCTAssertEqual(error as? WikiError, .server(locked))
        }
        XCTAssertTrue(WikiSearch.prompt("x", offset: 0, limit: 5).contains("kb_new_session"))
    }

    func testSearchWithoutSignIn() async throws {
        let c = try searchConfig([#"{"type":"system","subtype":"init","mcp_servers":[{"name":"kb","status":"needs-auth"}]}"#])
        do { _ = try await WikiSearch.run(c, query: "x", timeout: 10); XCTFail("should fail") } catch {
            XCTAssertEqual(error as? WikiError, .needsSignIn)
        }
    }

    func testSkill() {
        XCTAssertEqual(WikiSkill.query(in: " /kb  green ledger\n"), "green ledger")
        XCTAssertEqual(WikiSkill.query(in: "/Wiki"), "")
        XCTAssertNil(WikiSkill.query(in: "/kbx"))
        XCTAssertNil(WikiSkill.query(in: "see /kb a"))
        XCTAssertEqual(WikiSkill.matches("/"), ["/kb", "/wiki"])
        XCTAssertEqual(WikiSkill.matches("/w"), ["/wiki"])
        XCTAssertEqual(WikiSkill.matches("/kb a"), [])
        // claude would read a leading slash as its own command.
        XCTAssertFalse(WikiSkill.prompt("a").hasPrefix("/"))
        XCTAssertEqual(WikiSkill.display(WikiSkill.prompt("green ledger")), "/wiki green ledger")
        // As an earlier version wrote it.
        XCTAssertEqual(WikiSkill.display("Look this up in the company wiki (Some Name): a\n\n[app instructions] x"), "/wiki a")
        XCTAssertEqual(WikiSkill.display("hello"), "hello")
    }

    func testConversationList() {
        let a = WikiConversation(title: "A"), b = WikiConversation(title: "B")
        XCTAssertEqual(WikiConversation.saving(a, in: [b, a]).map(\.title), ["A", "B"])
        XCTAssertEqual(WikiConversation.saving(WikiConversation(), in: [b]).map(\.title), ["B"])
        XCTAssertEqual(WikiConversation.saving(a, in: [b], max: 1).map(\.title), ["A"])
        XCTAssertEqual(WikiConversation.title(from: "what\n is  this"), "what is this")
    }
}

private final class Box: @unchecked Sendable {
    private let lock = NSLock()
    private var v: String?
    func set(_ s: String) { lock.lock(); v = s; lock.unlock() }
    var value: String? { lock.lock(); defer { lock.unlock() }; return v }
}
