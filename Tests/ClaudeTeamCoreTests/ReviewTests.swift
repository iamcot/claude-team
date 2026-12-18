import XCTest
@testable import ClaudeTeamCore

final class ReviewTests: XCTestCase {
    func testLensesFollowTheChangedFiles() {
        XCTAssertEqual(ReviewLens.pick(paths: ["/r/README.md", "/r/data.csv"]), [])
        XCTAssertEqual(ReviewLens.pick(paths: ["/r/srv/sync.js"]), [.correctness, .performance, .security])
        XCTAssertEqual(ReviewLens.pick(paths: ["/r/srv/sync.js", "/r/app/webapp/view/Main.view.xml"]),
                       [.correctness, .performance, .security, .usability])
    }

    func testCodeAndUIFiles() {
        XCTAssertTrue(ReviewLens.isCode("/r/a.swift"))
        XCTAssertTrue(ReviewLens.isCode("/r/db/schema.cds"))
        XCTAssertFalse(ReviewLens.isCode("/r/notes.md"))
        XCTAssertFalse(ReviewLens.isCode("/r/pom.xml"))
        XCTAssertTrue(ReviewLens.isUI("/r/src/Button.tsx"))
        XCTAssertTrue(ReviewLens.isUI("/r/Sources/App/Views/Panel.swift"))
        XCTAssertTrue(ReviewLens.isUI("/r/Sources/App/SettingsView.swift"))
        XCTAssertTrue(ReviewLens.isUI("/r/webapp/fragment/Dialog.fragment.xml"))
        XCTAssertFalse(ReviewLens.isUI("/r/srv/handler.js"))
        XCTAssertFalse(ReviewLens.isUI("/r/Sources/Core/Store.swift"))
    }

    func testParseChecks() {
        let v: JSONValue = .array([
            ["lens": "perf", "claim": "Query inside the loop", "verdict": "broken", "evidence": "1 query per row",
             "file": "/r/srv/sync.js", "line": 42, "proof": "test: 10 rows → 10 queries, 100 rows → 100"],
            ["lens": "nonsense", "claim": "Empty list handled", "verdict": "holds", "line": "7"],
            ["lens": "sec", "verdict": "broken"],
        ])
        let c = ReviewCheck.parse(v)
        XCTAssertEqual(c.count, 2, "an entry without a claim is dropped")
        XCTAssertEqual(c[0].lens, .performance)
        XCTAssertEqual(c[0].verdict, .broken)
        XCTAssertEqual(c[0].line, 42)
        XCTAssertEqual(c[1].lens, .correctness, "unknown lens falls back to correctness")
        XCTAssertEqual(c[1].line, 7)
        XCTAssertEqual(ReviewCheck.parse(nil), [])
    }

    private func review(_ checks: [ReviewCheck], status: ReviewStatus = .done) -> ThreadReview {
        ThreadReview(targetId: "t1", reviewerId: "r1", reviewerEngine: .codex,
                     lenses: [.correctness, .performance, .security], status: status, checks: checks)
    }

    func testBadgeAndMarks() {
        let r = review([
            ReviewCheck(lens: .correctness, claim: "a", verdict: .holds),
            ReviewCheck(lens: .performance, claim: "b", verdict: .broken),
            ReviewCheck(lens: .performance, claim: "c", verdict: .open),
        ])
        XCTAssertEqual(r.badge, "Correct ✓ · Perf 1✗ · Sec –")
        XCTAssertEqual(r.broken.count, 1)
        XCTAssertEqual(review([ReviewCheck(lens: .security, claim: "x", verdict: .open)]).mark(.security), "1?")
    }

    func testReportSectionAndFixRequest() {
        let r = review([ReviewCheck(lens: .security, claim: "Tenant id taken from the request body", verdict: .broken,
                                    evidence: "another tenant's rows come back", file: "/r/srv/api.js", line: 9,
                                    proof: "line one\nline two")])
        let s = r.reportSection()
        XCTAssertTrue(s.hasPrefix("[review by codex, round 1] "))
        XCTAssertTrue(s.contains("[Sec] Tenant id taken from the request body (api.js:9)"))
        let fix = r.fixRequest() ?? ""
        XCTAssertTrue(fix.contains("it must fail before the fix"))
        XCTAssertTrue(fix.contains("   line two"))
        XCTAssertNil(review([ReviewCheck(lens: .security, claim: "ok", verdict: .holds)]).fixRequest())
        XCTAssertTrue(review([], status: .failed).reportSection(reviewerText: "crashed").contains("did not finish: crashed"))
    }

    func testCombinedReportCutsTheWriterFirst() {
        let section = String(repeating: "r", count: 300)
        let out = ThreadReview.combinedReport(writer: String(repeating: "w", count: 5000), review: section, limit: 1500)
        XCTAssertLessThanOrEqual(out.count, 1500)
        XCTAssertTrue(out.hasSuffix(section))
        XCTAssertEqual(ThreadReview.combinedReport(writer: nil, review: "x", limit: 100), "x")
        XCTAssertEqual(ThreadReview.combinedReport(writer: "short", review: "rev", limit: 1500), "short\n\nrev")
    }

    func testStoreRoundTrip() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("rv-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: home) }
        let store = ReviewStore(projectId: "p1", home: home)
        var r = review([ReviewCheck(lens: .performance, claim: "N+1", verdict: .broken, proof: "count")])
        r.updatedAt = Date(timeIntervalSince1970: 1_700_000_000)
        try store.save(r)
        XCTAssertEqual(store.loadAll()["t1"], r)
        store.delete(targetId: "t1")
        XCTAssertTrue(store.loadAll().isEmpty)
    }

    func testTouchedPaths() {
        let items = [
            ChatItem(kind: .assistant, toolCalls: [
                ToolCallItem(id: "1", name: "Edit", summary: "/r/a.swift", status: .done),
                ToolCallItem(id: "2", name: "Read", summary: "/r/b.swift", status: .done),
                ToolCallItem(id: "3", name: "Write", summary: "/r/a.swift", status: .done),
                ToolCallItem(id: "4", name: "Write", summary: "/r/very/long/pa…", status: .done),
                ToolCallItem(id: "5", name: "Edit", summary: "/r/c.swift", status: .error),
            ]),
            ChatItem(kind: .user, toolCalls: [ToolCallItem(id: "6", name: "Edit", summary: "/r/d.swift")]),
        ]
        XCTAssertEqual(ReviewPlan.touchedPaths(items), ["/r/a.swift"])
    }

    func testReviewerIsAnotherEngineOrModel() {
        XCTAssertEqual(ReviewPlan.reviewer(writerEngine: .claude, writerModel: "opus", codexAvailable: true).engine, .codex)
        let noCodex = ReviewPlan.reviewer(writerEngine: .claude, writerModel: "claude-opus-4", codexAvailable: false)
        XCTAssertEqual(noCodex.engine, .claude)
        XCTAssertEqual(noCodex.model, "sonnet")
        XCTAssertEqual(ReviewPlan.reviewer(writerEngine: .claude, writerModel: nil, codexAvailable: false).model, "opus")
        XCTAssertEqual(ReviewPlan.reviewer(writerEngine: .codex, writerModel: nil, codexAvailable: true).engine, .claude)
    }

    func testLanguageHint() {
        XCTAssertEqual(ReviewPlan.languageHint("sửa giúp anh cái lỗi này"), "Vietnamese")
        XCTAssertNil(ReviewPlan.languageHint("fix the sync job"))
        XCTAssertNil(ReviewPlan.languageHint(nil))
    }

    func testPromptCarriesCriteriaAndFiles() {
        let p = ReviewPrompts.task(targetTitle: "Sync job", writerEngine: .claude, writerReport: "Done.", cwd: "/r",
                                   base: "main", files: ["/r/srv/sync.js"], lenses: [.performance],
                                   language: "Vietnamese", criteria: { _ in "CRITERION-XYZ" })
        XCTAssertTrue(p.contains("CRITERION-XYZ"))
        XCTAssertTrue(p.contains("/r/srv/sync.js"))
        XCTAssertTrue(p.contains("review_checks"))
        XCTAssertTrue(p.contains("Vietnamese"))
    }

    func testCriteriaNoteIsSeededAndEditable() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("rm-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: home) }
        let memory = ProjectMemory(projectId: "p1", home: home)
        XCTAssertEqual(memory.reviewCriteria(.security), ReviewLens.security.defaultCriteria)
        XCTAssertTrue(memory.list().contains("review/security.md"))
        try memory.write("review/security.md", content: "- Our rule: never log tokens")
        XCTAssertEqual(memory.reviewCriteria(.security), "- Our rule: never log tokens")
    }
}
