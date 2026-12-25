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
        store.delete(key: "t1")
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

    func testKindsKeysAndBadges() throws {
        XCTAssertEqual(ThreadReview.key(.review, "t1"), "t1")
        XCTAssertEqual(ThreadReview.key(.mutation, "t1"), "t1.mutation")
        let m = ThreadReview(kind: .mutation, targetId: "t1", reviewerId: "r2", reviewerEngine: .claude,
                             reviewerModel: "opus", lenses: [.correctness], status: .done, checks: [
                                ReviewCheck(lens: .correctness, claim: "a", verdict: .holds),
                                ReviewCheck(lens: .correctness, claim: "b", verdict: .broken),
                                ReviewCheck(lens: .correctness, claim: "c", verdict: .broken),
                             ])
        XCTAssertEqual(m.badge, "Mutation test: 1 killed · 2 survived")
        XCTAssertTrue(m.reportSection().hasPrefix("[mutation test by claude opus] "))
        XCTAssertTrue(m.fixRequest()?.contains("no test failed") == true)
        let t = ThreadReview(kind: .ticket, targetId: "t1", reviewerId: "r3", reviewerEngine: .codex,
                             lenses: [.correctness], status: .done, checks: [ReviewCheck(lens: .correctness, claim: "x", verdict: .open)])
        XCTAssertEqual(t.badge, "Ticket tests: 0 pass · 0 fail · 1 ?")

        // Several kinds for one thread live side by side in the store; files from before kinds read as reviews.
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("rk-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: home) }
        let store = ReviewStore(projectId: "p1", home: home)
        try store.save(m)
        try store.save(review([]))
        XCTAssertEqual(Set(store.loadAll().keys), ["t1", "t1.mutation"])
        let old = #"{"targetId":"t9","reviewerId":"r9","reviewerEngine":"codex","lenses":["security"],"status":"done","updatedAt":1700000000}"#
        try Data(old.utf8).write(to: store.dir.appendingPathComponent("t9.json"))
        XCTAssertEqual(store.loadAll()["t9"]?.kind, .review)
    }

    func testJiraKeys() {
        XCTAssertEqual(ReviewPlan.jiraKeys("Fix ABC-1234 and ABC-1234, see XYZ-77 (UTF-8, ISO-8601)"), ["ABC-1234", "XYZ-77"])
        XCTAssertEqual(ReviewPlan.jiraKeys("no ticket here"), [])
    }

    private func git(_ args: [String], _ cwd: String) {
        let r = Git.run(["-c", "user.name=t", "-c", "user.email=t@t"] + args, cwd: cwd)
        XCTAssertTrue(r.ok, "git \(args.joined(separator: " ")): \(r.err)")
    }

    func testSnapshotRebuildsTheChangesInACopy() throws {
        let fm = FileManager.default
        let repo = fm.temporaryDirectory.appendingPathComponent("snap-\(UUID().uuidString)").path
        defer { try? fm.removeItem(atPath: repo) }
        try fm.createDirectory(atPath: repo + "/src", withIntermediateDirectories: true)
        try "let a = 1\n".write(toFile: repo + "/src/a.swift", atomically: true, encoding: .utf8)
        git(["init", "-q"], repo)
        git(["add", "-A"], repo)
        git(["commit", "-q", "-m", "base"], repo)
        // The thread's changes: an edit, a new file, and a dependency folder git ignores.
        try "let a = 2\n".write(toFile: repo + "/src/a.swift", atomically: true, encoding: .utf8)
        try "let b = 1\n".write(toFile: repo + "/src/b.swift", atomically: true, encoding: .utf8)
        try "node_modules/\n".write(toFile: repo + "/.gitignore", atomically: true, encoding: .utf8)
        try fm.createDirectory(atPath: repo + "/node_modules/lib", withIntermediateDirectories: true)

        let changes = try XCTUnwrap(Snapshot.changes(in: repo, baseBranch: nil))
        XCTAssertFalse(changes.isEmpty)
        XCTAssertEqual(Set(changes.untracked.keys), ["src/b.swift", ".gitignore"])

        guard case .success(let copy) = Snapshot.make(repo: repo, name: "t", base: changes.base) else { return XCTFail("no copy") }
        XCTAssertEqual(try String(contentsOfFile: copy + "/src/a.swift", encoding: .utf8), "let a = 1\n", "the copy starts at the base")
        XCTAssertTrue(fm.fileExists(atPath: copy + "/node_modules/lib"), "dependency folders are linked")

        // Tests from the ticket: the checker's own file is committed, then the thread's changes go in.
        try "test\n".write(toFile: copy + "/src/a.ticket.test.swift", atomically: true, encoding: .utf8)
        Snapshot.commitAll(copy, message: "tests")
        XCTAssertEqual(Snapshot.apply(changes, to: copy), [])
        XCTAssertEqual(try String(contentsOfFile: copy + "/src/a.swift", encoding: .utf8), "let a = 2\n")
        XCTAssertTrue(fm.fileExists(atPath: copy + "/src/b.swift"))
        XCTAssertEqual(try String(contentsOfFile: repo + "/src/a.swift", encoding: .utf8), "let a = 2\n", "the project is untouched")

        Snapshot.remove(repo: repo, path: copy)
        XCTAssertFalse(fm.fileExists(atPath: copy))
    }

    func testCopyPromptsSayWhatTheCopyIs() {
        let m = ReviewPrompts.mutation(targetTitle: "Sync", cwd: "/r/.claude-team/checks/m", projectRoot: "/r",
                                       files: ["/r/srv/sync.js"], language: nil)
        XCTAssertTrue(m.contains("/r/srv/sync.js"))
        XCTAssertTrue(m.contains("absolute path in the real project: replace your copy's folder with /r"))
        let t1 = ReviewPrompts.ticketTests(targetTitle: "Sync", requirement: "Skip archived rows", jiraKeys: ["ABC-1"],
                                           cwd: "/c", language: "Vietnamese")
        XCTAssertTrue(t1.contains("BEFORE that change"))
        XCTAssertTrue(t1.contains("ABC-1"))
        XCTAssertFalse(t1.contains("review_checks,"), "phase 1 does not record yet")
        let t2 = ReviewPrompts.ticketRun(projectRoot: "/r", problems: ["git apply: conflict"], language: nil)
        XCTAssertTrue(t2.contains("conflict"))
        XCTAssertTrue(t2.contains("review_checks"))
    }

    func testCheckBoardGroupsByFileAndLine() {
        let root = "/work/wt"
        let review = ThreadReview(targetId: "t", reviewerId: "r", reviewerEngine: .codex, lenses: [.correctness, .performance],
                                  status: .done, checks: [
            ReviewCheck(lens: .performance, claim: "query per tenant", verdict: .broken, file: "/work/wt/Sources/Sync.swift", line: 85),
            ReviewCheck(lens: .correctness, claim: "empty list", verdict: .holds, file: "Sources/Sync.swift", line: 12),
            ReviewCheck(lens: .correctness, claim: "resume", verdict: .open),
        ])
        let mutation = ThreadReview(kind: .mutation, targetId: "t", reviewerId: "m", reviewerEngine: .codex,
                                    lenses: [.correctness], status: .done, checks: [
            ReviewCheck(lens: .correctness, claim: "count > 0 → >= 0", verdict: .broken,
                        file: "/work/repo/.claude-team/checks/mutation-sync-ab12cd/Sources/Sync.swift", line: 86),
            ReviewCheck(lens: .correctness, claim: "delay * 2 → + 2", verdict: .broken,
                        file: "/work/repo/.claude-team/checks/mutation-sync-ab12cd/Sources/Retry.swift", line: 15),
        ])
        let b = CheckBoard(reviews: [review, mutation], root: root, otherRoots: ["/work/repo"], exists: { _ in true })
        XCTAssertEqual(b.files.map(\.path), ["Sources/Retry.swift", "Sources/Sync.swift"])
        XCTAssertEqual(b.files[1].lines.map(\.line), [12, 85, 86])
        XCTAssertEqual(b.files[1].openPath, "/work/wt/Sources/Sync.swift")
        XCTAssertEqual(b.loose.map(\.check.claim), ["resume"])
        // Previous/Next order: file by file, line by line.
        XCTAssertEqual(b.problems.map(\.check.claim), ["delay * 2 → + 2", "query per tenant", "count > 0 → >= 0"])
        XCTAssertEqual(b.verdict, "Not ready to merge: 3 problems proven, 1 open")
        XCTAssertEqual(b.blindLenses, [.security, .usability])
        XCTAssertEqual(b.files[1].lines[1].worst, .broken)
        XCTAssertEqual(b.files[1].lines[0].worst, .holds)

        // A test file that only exists in the check's copy opens there.
        let ticket = ThreadReview(kind: .ticket, targetId: "t", reviewerId: "k", reviewerEngine: .codex, lenses: [.correctness],
                                  status: .done, checks: [
            ReviewCheck(lens: .correctness, claim: "AC3 retries at most 3 times", verdict: .broken,
                        file: "/work/repo/.claude-team/checks/ticket-sync-ff00aa/Tests/Retry.ticket.test.swift", line: 4),
        ])
        let t = CheckBoard(reviews: [ticket], root: root, exists: { $0.hasPrefix("/work/wt/Sources") })
        XCTAssertEqual(t.files.first?.path, "Tests/Retry.ticket.test.swift")
        XCTAssertEqual(t.files.first?.openPath, "/work/repo/.claude-team/checks/ticket-sync-ff00aa/Tests/Retry.ticket.test.swift")
    }

    func testCheckBoardVerdicts() {
        func board(_ checks: [ReviewCheck], status: ReviewStatus = .done) -> CheckBoard {
            CheckBoard(reviews: [ThreadReview(targetId: "t", reviewerId: "r", reviewerEngine: .codex, lenses: [.correctness],
                                              status: status, checks: checks)], root: "/w", exists: { _ in false })
        }
        XCTAssertEqual(CheckBoard(reviews: [], root: "/w").verdict, "Nothing checked yet")
        XCTAssertEqual(board([], status: .running).verdict, "Checking…")
        XCTAssertEqual(board([], status: .failed).verdict, "The checks did not finish")
        XCTAssertEqual(board([ReviewCheck(lens: .correctness, claim: "a", verdict: .holds)]).verdict, "No problems proven")
        XCTAssertEqual(board([ReviewCheck(lens: .correctness, claim: "a", verdict: .open)]).verdict, "No problems proven, 1 still open")
        XCTAssertEqual(board([ReviewCheck(lens: .correctness, claim: "a", verdict: .broken)]).verdict, "Not ready to merge: 1 problem proven")
        // Outside every root: the path stays as written, and opens as written.
        let b = board([ReviewCheck(lens: .correctness, claim: "a", verdict: .broken, file: "/elsewhere/x.swift", line: 1)])
        XCTAssertEqual(b.files.first?.path, "/elsewhere/x.swift")
        XCTAssertEqual(b.files.first?.openPath, "/elsewhere/x.swift")
    }

    func testFixRequestForOneFinding() {
        let a = ReviewCheck(lens: .correctness, claim: "alpha bug", verdict: .broken)
        let c = ReviewCheck(lens: .correctness, claim: "beta bug", verdict: .broken)
        let r = ThreadReview(targetId: "t", reviewerId: "r", reviewerEngine: .codex, lenses: [.correctness], status: .done,
                             checks: [a, c])
        let one = r.fixRequest(only: [c]) ?? ""
        XCTAssertTrue(one.contains("1. [Correctness and edge cases] beta bug"))
        XCTAssertFalse(one.contains("alpha bug"))
        XCTAssertNil(r.fixRequest(only: [ReviewCheck(lens: .security, claim: "not in the run", verdict: .broken)]))
    }
}
