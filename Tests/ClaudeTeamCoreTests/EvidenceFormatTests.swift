import XCTest
@testable import ClaudeTeamCore

final class EvidenceFormatTests: XCTestCase {
    func testJSONLogLine() {
        let l = LogLine.parse(#"{"level":"error","msg":"Validation failed","timestamp":"2026-12-15T08:38:42.123Z","req":{"id":"abc"},"n":3}"#)
        XCTAssertEqual(l.level, "error")
        XCTAssertEqual(l.severity, .error)
        XCTAssertEqual(l.message, "Validation failed")
        XCTAssertEqual(l.shortTime, "08:38:42.123")
        XCTAssertEqual(l.fields.map(\.key), ["n", "req.id"])
    }

    func testPinoLevelAndPrefix() {
        let l = LogLine.parse(#"2026-12-15T08:38:42Z {"level":40,"message":"slow"}"#)
        XCTAssertEqual(l.level, "warn")
        XCTAssertEqual(l.time, "2026-12-15T08:38:42Z")
        XCTAssertEqual(l.message, "slow")
    }

    func testTextLogLine() {
        let l = LogLine.parse("2026-12-15 08:38:42,120 ERROR TaskNotReadyError for workflow 1bfe")
        XCTAssertEqual(l.level, "error")
        XCTAssertEqual(l.message, "TaskNotReadyError for workflow 1bfe")
        let plain = LogLine.parse("no time here")
        XCTAssertNil(plain.time)
        XCTAssertEqual(plain.message, "no time here")
    }

    func testCodeTokens() {
        var block = false
        let t = CodeTokens.tokens(#"await cds.run(UPDATE.entity(X)) // persist "a""#, hashComments: false, inBlock: &block)
        XCTAssertEqual(t.first?.kind, .keyword)
        XCTAssertEqual(t.last?.kind, .comment)
        XCTAssertTrue(t.contains { $0.text == "UPDATE" && $0.kind == .keyword })
        XCTAssertEqual(t.map(\.text).joined(), #"await cds.run(UPDATE.entity(X)) // persist "a""#)
        _ = CodeTokens.tokens("a /* start", hashComments: false, inBlock: &block)
        XCTAssertTrue(block)
        let next = CodeTokens.tokens("end */ x = 'y'", hashComments: false, inBlock: &block)
        XCTAssertFalse(block)
        XCTAssertEqual(next.first?.kind, .comment)
        XCTAssertTrue(next.contains { $0.text == "'y'" && $0.kind == .string })
    }

    func testLogIdsFromJsonAndText() {
        let ids = LogIds.extract([
            #"2026-12-15T08:42:35Z {"level":"error","msg":"x","correlation_id":"abc-123","tenant":"sa-prd","req":{"x-vcap-request-id":"r-9876"}}"#,
            "08:42:36 INFO done traceId=t0ff1ce workflowId=1bfe6060",
        ])
        XCTAssertEqual(ids["correlation_id"], "abc-123")
        XCTAssertEqual(ids["tenant"], "sa-prd")
        XCTAssertEqual(ids["request_id"], "r-9876")
        XCTAssertEqual(ids["trace_id"], "t0ff1ce")
        XCTAssertNil(ids["workflowId"])
        XCTAssertEqual(LogIds.sorted(ids).first?.key, "correlation_id")
    }
}
