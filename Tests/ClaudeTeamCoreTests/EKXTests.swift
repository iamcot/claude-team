import XCTest
@testable import ClaudeTeamCore

final class EKXTests: XCTestCase {
    static let hits = #"{"schema_version":1,"ok":true,"data":{"hits":[{"uri":"https://ekg.cloud.sap/SAP/S4H/SIR/SI/SustainabilityDataExchange6X1","label":"Sustainability Data Exchange","identifier":"6X1","unique_name":"Sustainability Data Exchange (6X1)","source_label":"SAP Scope Item Repository","stereotype_label":"04.02.03 Solution Process","domain_label":"SAP - S/4HANA - Scope Item Repository","type_label":"Scope Item"},{"uri":"https://ekg.cloud.sap/AP/SDM/S4HPVC/SDMLRO/3087324181689","label":"SUSTAINABILITY","identifier":"(30) (873) 24181689","unique_name":"(30) (873) 24181689","stereotype_label":"05.15.02.01.02 SDM:Leaf Repository Object","type_label":"Leaf Repository Object"}],"offset":0,"count":2}}"#
    static let empty = #"{"schema_version":1,"ok":true,"data":{"hits":[],"offset":0,"count":0}}"#
    static let uri = "https://ekg.cloud.sap/SAP/S4H/SIR/SI/SustainabilityDataExchange6X1"
    static let page = "https://ekx.cloud.sap/tools/search/detail?uri=https%3A%2F%2Fekg.cloud.sap%2FSAP%2FS4H%2FSIR%2FSI%2FSustainabilityDataExchange6X1"
    static let targets = "[Resource link: Open in EKX: \(uri)] \(page) (EKX Knowledge Graph entity page. Page has not been fetched.)\n"
        + #"{"schema_version":1,"ok":true,"data":{"targets":[],"entity_links":[{"subjecturi":"\#(uri)","url":"\#(page)"}]}}"#

    var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("ct-ekx-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    /// A shell script in the place of `claude`.
    private func fakeClaude(_ script: String) throws -> String {
        let f = dir.appendingPathComponent("claude")
        try ("#!/bin/sh\n" + script).write(to: f, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: f.path)
        return f.path
    }

    private func cli(_ script: String) throws -> EKXCLI { EKXCLI(claudePath: try fakeClaude(script), folder: dir.path) }

    // MARK: Results

    func testSearchPage() throws {
        let p = try EKXParser.page(Self.hits)
        XCTAssertEqual(p.items.count, 2)
        XCTAssertEqual(p.received, 2)
        XCTAssertFalse(p.unreadable)
        let i = p.items[0]
        XCTAssertEqual([i.label, i.identifier, i.type, i.stereotype, i.source, i.domain],
                       ["Sustainability Data Exchange", "6X1", "Scope Item", "04.02.03 Solution Process",
                        "SAP Scope Item Repository", "SAP - S/4HANA - Scope Item Repository"])
        XCTAssertEqual(i.webURL?.absoluteString, Self.page)
        XCTAssertNil(p.items[1].source)
    }

    func testEmptyErrorAndUnreadable() throws {
        let e = try EKXParser.page(Self.empty)
        XCTAssertTrue(e.items.isEmpty)
        XCTAssertFalse(e.unreadable)
        XCTAssertTrue(try EKXParser.page("something else").unreadable)
        XCTAssertThrowsError(try EKXParser.page(#"{"schema_version":1,"ok":false,"error":{"message":"bad filter"}}"#)) {
            XCTAssertEqual($0 as? EKXError, .server("bad filter"))
        }
    }

    func testHTMLIsNeverKept() {
        let i = EKXParser.item(["uri": "u", "label": "<b>A</b> &amp; B<script>alert(1)</script>", "note": "<ul><li>one</li><li>two</li></ul>", "less": "a < b"])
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
        let lines = [question, use("a", "mcp__ekx__ekx_kg_search"), result("a", .string(Self.hits))]
        XCTAssertEqual(EKXSources(transcript: Data(lines.joined(separator: "\n").utf8)).items.count, 2)
        let more = lines + [use("b", "mcp__ekx__ekx_kg_display_targets"), result("b", .array(parts))]
        let linked = EKXSources(transcript: Data(more.joined(separator: "\n").utf8)).items
        XCTAssertEqual(linked.map(\.label), ["Sustainability Data Exchange"])
        XCTAssertEqual(linked[0].page?.absoluteString, Self.page)
        XCTAssertTrue(EKXSources(transcript: Data((more + [question]).joined(separator: "\n").utf8)).items.isEmpty)
    }

    // MARK: claude mcp

    func testStatus() {
        func out(_ status: String) -> String { "ekx:\n  Scope: User config\n  Status: \(status)\n  Type: http\n  URL: https://mcp.ekx.cloud.sap/\n" }
        XCTAssertEqual(EKXCLI.parseStatus(out("✔ Connected")), .connected)
        XCTAssertEqual(EKXCLI.parseStatus(out("! Needs authentication")), .needsSignIn)
        XCTAssertEqual(EKXCLI.parseStatus(out("× Failed to connect\n  Issue: HTTP 401")), .needsSignIn)
        XCTAssertEqual(EKXCLI.parseStatus(out("× Failed to connect\n  Issue: host not found")), .failed("host not found"))
        XCTAssertEqual(EKXCLI.parseStatus("No MCP server named \"ekx\". Run `claude mcp add` to add one."), .notSetUp)
        XCTAssertEqual(EKXCLI.parseStatus("boom"), .failed("boom"))
    }

    /// `claude mcp login` needs a terminal; its page is passed on, and is not in the error text.
    func testSignInRunsInATerminal() async throws {
        let c = try cli("""
        test -t 0 && test -t 1 || { echo "this isn't an interactive terminal"; exit 1; }
        printf 'visit:\\n  \\033]8;;https://ekx.example/authorize?state=SECRET\\007link\\033]8;;\\007\\n'
        sleep 0.3
        test "$1 $2 $3" = "mcp login ekx" && test ! -e fail && exit 0
        echo "Denied. https://ekx.example/authorize?state=SECRET"; exit 1
        """)
        let seen = Box()
        try await c.signIn { seen.set($0.absoluteString) }
        XCTAssertEqual(seen.value, "https://ekx.example/authorize?state=SECRET")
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
        for c in [SessionFactory.wiki(claudePath: "/bin/claude", conversationId: "ekx:1", folder: "/tmp", model: nil),
                  SessionFactory.wikiSearch(claudePath: "/bin/claude", folder: "/tmp")] {
            let a = c.arguments()
            func value(_ flag: String) -> String? { a.firstIndex(of: flag).map { a[$0 + 1] } }
            XCTAssertFalse(value("--allowedTools")!.contains("sandbox"))
            XCTAssertTrue(value("--allowedTools")!.split(separator: ",").allSatisfy { $0.hasPrefix("mcp__ekx__") })
            XCTAssertTrue(value("--disallowedTools")!.contains("mcp__ekx__ekx_sandbox_*"))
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
        let call: JSONValue = ["type": "assistant", "message": ["content": [["type": "tool_use", "id": "t", "name": "mcp__ekx__ekx_kg_search", "input": [:]]]]]
        let result: JSONValue = ["type": "user", "message": ["content": [["type": "tool_result", "tool_use_id": "t", "content": .string(Self.hits)]]]]
        let c = try searchConfig([#"{"type":"system","subtype":"init","mcp_servers":[{"name":"ekx","status":"connected"}]}"#,
                                  call.compactString(), result.compactString()])
        let p = try await EKXSearch.run(c, query: "say \"hi\"", offset: 20, timeout: 10)
        XCTAssertEqual(p.items.count, 2)
        let asked = try String(contentsOf: dir.appendingPathComponent("asked"), encoding: .utf8)
        XCTAssertTrue(asked.contains("20"))
    }

    /// The server locks its tools until `ekx_new_session`: a refused call is not the end when a later one works.
    func testSearchAfterARefusedCall() async throws {
        let locked = "This tool is locked: call ekx_new_session first, then pass the returned session_id on every tool call."
        func call(_ id: String) -> String {
            #"{"type":"assistant","message":{"content":[{"type":"tool_use","id":"\#(id)","name":"mcp__ekx__ekx_kg_search","input":{}}]}}"#
        }
        func result(_ id: String, _ text: String, error: Bool) -> String {
            let v: JSONValue = ["type": "user", "message": ["content": [["type": "tool_result", "tool_use_id": .string(id), "content": .string(text), "is_error": .bool(error)]]]]
            return v.compactString()
        }
        let refused = [call("a"), result("a", locked, error: true)]
        let good = try await EKXSearch.run(try searchConfig(refused + [call("b"), result("b", Self.hits, error: false)]), query: "x", timeout: 10)
        XCTAssertEqual(good.items.count, 2)
        let end = #"{"type":"result","subtype":"success","is_error":false,"result":"done"}"#
        do { _ = try await EKXSearch.run(try searchConfig(refused + [end]), query: "x", timeout: 10); XCTFail("should fail") } catch {
            XCTAssertEqual(error as? EKXError, .server(locked))
        }
        XCTAssertTrue(EKXSearch.prompt("x", offset: 0, limit: 5).contains("ekx_new_session"))
    }

    func testSearchWithoutSignIn() async throws {
        let c = try searchConfig([#"{"type":"system","subtype":"init","mcp_servers":[{"name":"ekx","status":"needs-auth"}]}"#])
        do { _ = try await EKXSearch.run(c, query: "x", timeout: 10); XCTFail("should fail") } catch {
            XCTAssertEqual(error as? EKXError, .needsSignIn)
        }
    }

    func testSkill() {
        XCTAssertEqual(EKXSkill.query(in: " /ekx  green ledger\n"), "green ledger")
        XCTAssertEqual(EKXSkill.query(in: "/Wiki"), "")
        XCTAssertNil(EKXSkill.query(in: "/ekxtra"))
        XCTAssertNil(EKXSkill.query(in: "see /ekx a"))
        XCTAssertEqual(EKXSkill.matches("/"), ["/ekx", "/wiki"])
        XCTAssertEqual(EKXSkill.matches("/w"), ["/wiki"])
        XCTAssertEqual(EKXSkill.matches("/ekx a"), [])
        // claude would read a leading slash as its own command.
        XCTAssertFalse(EKXSkill.prompt("a").hasPrefix("/"))
        XCTAssertEqual(EKXSkill.display(EKXSkill.prompt("green ledger")), "/ekx green ledger")
        XCTAssertEqual(EKXSkill.display("hello"), "hello")
    }

    func testConversationList() {
        let a = EKXConversation(title: "A"), b = EKXConversation(title: "B")
        XCTAssertEqual(EKXConversation.saving(a, in: [b, a]).map(\.title), ["A", "B"])
        XCTAssertEqual(EKXConversation.saving(EKXConversation(), in: [b]).map(\.title), ["B"])
        XCTAssertEqual(EKXConversation.saving(a, in: [b], max: 1).map(\.title), ["A"])
        XCTAssertEqual(EKXConversation.title(from: "what\n is  this"), "what is this")
    }
}

private final class Box: @unchecked Sendable {
    private let lock = NSLock()
    private var v: String?
    func set(_ s: String) { lock.lock(); v = s; lock.unlock() }
    var value: String? { lock.lock(); defer { lock.unlock() }; return v }
}
