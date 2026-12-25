import XCTest
@testable import ClaudeTeamCore

final class LogDiffTests: XCTestCase {
    func testSameStatementWithOtherIdsIsOneRow() {
        XCTAssertEqual(LogDiff.template("Loaded form 1bfe6060-1111-2222-3333-444455556666 in 12 ms"),
                       LogDiff.template("Loaded form 9a9a9a9a-1111-2222-3333-444455556666 in 80 ms"))
        XCTAssertEqual(LogDiff.stripped("call id=1bfe6060-1111-2222-3333-444455556666"),
                       LogDiff.stripped("call id=00000000-1111-2222-3333-444455556666"))
        XCTAssertNotEqual(LogDiff.stripped("Billing replied 201"), LogDiff.stripped("Billing replied 400"))
    }

    func testFindsWhereTheRequestsPart() {
        let good = [
            #"{"level":"info","msg":"submit form","correlation_id":"c-1"}"#,
            "2026-12-15T08:38:42Z INFO mapping customer 1bfe6060-1111-2222-3333-444455556666",
            "2026-12-15T08:38:43Z INFO Billing replied status=201",
            "2026-12-15T08:38:44Z INFO workflow task created",
        ]
        let bad = [
            #"{"level":"info","msg":"submit form","correlation_id":"c-2"}"#,
            "2026-12-15T09:10:00Z INFO mapping customer 9a9a9a9a-1111-2222-3333-444455556666",
            "2026-12-15T09:10:00Z WARN no country code, using default",
            "2026-12-15T09:10:01Z INFO Billing replied status=400",
        ]
        let r = LogDiff.align(good: good, bad: bad)
        XCTAssertEqual(r.rows.map(\.kind), [.same, .same, .onlyBad, .changed, .onlyGood])
        XCTAssertEqual(r.split, 2)
        XCTAssertEqual(LogDiff.message(r.rows[2].bad!), "no country code, using default")
    }

    func testOnlyChangedValues() {
        let r = LogDiff.align(good: ["INFO Billing replied status=201"], bad: ["INFO Billing replied status=400"])
        XCTAssertEqual(r.rows.map(\.kind), [.changed])
        XCTAssertEqual(r.split, 0)
        XCTAssertNil(LogDiff.align(good: ["a b"], bad: ["a b"]).split)
        XCTAssertEqual(LogDiff.align(good: [], bad: ["x"]).rows.map(\.kind), [.onlyBad])
    }

    func testTimelineFromLogTimesAndClockTimes() {
        var s1 = IncidentStep(order: 1, title: "App submits", status: .ok)
        s1.attachments = [IncidentAttachment(kind: "log", lines: [
            #"{"level":"info","msg":"a","@timestamp":"2026-12-15T08:00:00.000Z"}"#,
            #"{"level":"info","msg":"b","@timestamp":"2026-12-15T08:00:00.250Z"}"#,
        ])]
        let s2 = IncidentStep(order: 2, title: "Hook back", time: "08:14:00", status: .ok)
        var s3 = IncidentStep(order: 3, title: "Task", status: .notFound)
        s3.startedAt = nil
        var s4 = IncidentStep(order: 4, title: "Retry", status: .failed)
        s4.startedAt = "2026-12-15 08:20:00,500"
        s4.endedAt = "2026-12-15T09:20:01.500+01:00"
        let bars = IncidentTimeline.bars([s4, s3, s2, s1])
        XCTAssertEqual(bars.map(\.order), [1, 2, 4])
        XCTAssertEqual(bars[0].duration, 0.25, accuracy: 0.001)
        XCTAssertEqual(bars[1].start.timeIntervalSince(bars[0].start), 14 * 60, accuracy: 0.001)
        XCTAssertEqual(bars[2].duration, 1, accuracy: 0.001)
        XCTAssertEqual(IncidentTimeline.format(0.084), "84 ms")
        XCTAssertEqual(IncidentTimeline.format(723), "12m 3s")
        XCTAssertEqual(IncidentTimeline.format(3 * 86400 + 7200), "3d 2h")
        XCTAssertNotNil(IncidentTimeline.fullDate("1734251922123"))
    }
}
