import XCTest
@testable import ClaudeTeamCore

final class UsageTests: XCTestCase {
    func testCostMeterRunningTotal() {
        var m = CostMeter()
        m.processStarted(resumed: false)
        XCTAssertEqual(m.turnCost(total: 0.10), 0.10, accuracy: 1e-9)
        XCTAssertEqual(m.turnCost(total: 0.25), 0.15, accuracy: 1e-9)
        XCTAssertEqual(m.turnCost(total: nil), 0)
        XCTAssertEqual(m.last, 0.25, accuracy: 1e-9)
    }

    func testCostMeterResumeRestoresTotal() {
        // claude ≥ 2.1.277 restores the session's total on resume.
        var m = CostMeter(last: 0.25)
        m.processStarted(resumed: true)
        XCTAssertEqual(m.turnCost(total: 0.30), 0.05, accuracy: 1e-9)
        // Older versions start at zero after a resume: a total below the last one is a new counter.
        var old = CostMeter(last: 0.25)
        old.processStarted(resumed: true)
        XCTAssertEqual(old.turnCost(total: 0.04), 0.04, accuracy: 1e-9)
    }

    func testCostMeterFreshSessionStartsAtZero() {
        var m = CostMeter(last: 0.25)
        m.processStarted(resumed: false)
        XCTAssertEqual(m.turnCost(total: 0.30), 0.30, accuracy: 1e-9)
    }

    func testCacheCheck() {
        let low = TokenUsage(inputTokens: 9_000, cacheReadInputTokens: 1_000)
        let good = TokenUsage(inputTokens: 1_000, cacheReadInputTokens: 9_000)
        XCTAssertFalse(CacheCheck.isLow(turnsThisProcess: 2, last: low, gap: 10))
        XCTAssertTrue(CacheCheck.isLow(turnsThisProcess: 3, last: low, gap: 10))
        XCTAssertFalse(CacheCheck.isLow(turnsThisProcess: 3, last: good, gap: 10))
        XCTAssertFalse(CacheCheck.isLow(turnsThisProcess: 3, last: low, gap: 600), "idle gap: normal miss")
        XCTAssertFalse(CacheCheck.isLow(turnsThisProcess: 3, last: TokenUsage(inputTokens: 100), gap: 10), "tiny turn")
    }

    func testUsageStoreTotals() throws {
        let db = try Database(path: ":memory:")
        try db.migrate(Schema.migrations)
        let p = Project(name: "A", folder: "/tmp/a")
        try ProjectStore(db: db).insert(p)
        let s = UsageStore(db: db)
        let t = TokenUsage(inputTokens: 10, outputTokens: 5, cacheReadInputTokens: 30, cacheCreationInputTokens: 60)
        try s.record(projectId: p.id, threadId: "orch", UsageSample(sessionId: "s1", costUSD: 0.1, cumulativeUSD: 0.1, tokens: t))
        try s.record(projectId: p.id, threadId: "orch", UsageSample(sessionId: "s1", costUSD: 0.2, cumulativeUSD: 0.3, tokens: t))
        try s.record(projectId: p.id, threadId: "t1", UsageSample(sessionId: "s2", costUSD: 0.5, cumulativeUSD: 0.5, tokens: t))
        let all = try s.totals(projectId: p.id)
        XCTAssertEqual(all.costUSD, 0.8, accuracy: 1e-9)
        XCTAssertEqual(all.turns, 3)
        XCTAssertEqual(all.tokens.totalInput, 300)
        let by = try s.byThread(projectId: p.id)
        XCTAssertEqual(by["orch"]?.turns, 2)
        XCTAssertEqual(by["t1"]?.costUSD ?? 0, 0.5, accuracy: 1e-9)
        XCTAssertEqual(try s.lastCumulative(sessionId: "s1") ?? 0, 0.3, accuracy: 1e-9)
        XCTAssertNil(try s.lastCumulative(sessionId: "nope"))
        XCTAssertEqual(try s.byProject()[p.id]?.turns, 3)
        // Removing the project removes its usage.
        try ProjectStore(db: db).delete(id: p.id)
        XCTAssertEqual(try s.totals(projectId: p.id).turns, 0)
    }

    func testRedact() {
        let r = Diagnostics.redact([
            "claudeteam.apiToken": "abc",
            "env.HTTPS_PROXY": "http://me:secret@proxy.corp:8080",
            "claudeteam.maxThreads": "3",
        ])
        XCTAssertEqual(r["claudeteam.apiToken"], "<redacted>")
        XCTAssertEqual(r["env.HTTPS_PROXY"], "http://<redacted>@proxy.corp:8080")
        XCTAssertEqual(r["claudeteam.maxThreads"], "3")
        XCTAssertEqual(Diagnostics.redactURLCredentials("http://proxy:8080/a@b"), "http://proxy:8080/a@b")
    }

    func testSyncProvider() {
        let home = NSHomeDirectory()
        XCTAssertEqual(Diagnostics.syncProvider(home + "/Library/Mobile Documents/com~apple~CloudDocs/x"), "iCloud Drive")
        XCTAssertEqual(Diagnostics.syncProvider(home + "/Library/CloudStorage/Dropbox/x"), "Dropbox")
        XCTAssertNil(Diagnostics.syncProvider("/tmp/x"))
    }

    func testDiagLogRotates() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ct-log-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let log = DiagLog(directory: dir, maxBytes: 200)
        for i in 0..<20 { log.log("event \(i)") }
        XCTAssertTrue(FileManager.default.fileExists(atPath: log.oldFileURL.path))
        let size = try FileManager.default.attributesOfItem(atPath: log.fileURL.path)[.size] as? Int ?? 0
        XCTAssertLessThanOrEqual(size, 200)
    }

    func testWorktreeCommitAndRemove() throws {
        let repo = FileManager.default.temporaryDirectory.appendingPathComponent("ct-wt-\(UUID().uuidString)").path
        defer { try? FileManager.default.removeItem(atPath: repo) }
        try FileManager.default.createDirectory(atPath: repo, withIntermediateDirectories: true)
        for args in [["init", "-q", "-b", "main"], ["config", "user.email", "t@t"], ["config", "user.name", "t"],
                     ["commit", "-q", "--allow-empty", "-m", "init"]] {
            XCTAssertTrue(Git.run(args, cwd: repo).ok, "git \(args)")
        }
        let wt = repo + "/.claude-team/worktrees/a"
        XCTAssertTrue(Git.addWorktree(repo: repo, path: wt, branch: "ct/a", base: "main").ok)
        try "hi".write(toFile: wt + "/f.txt", atomically: true, encoding: .utf8)
        XCTAssertEqual(WorktreeOps.uncommitted(wt).count, 1)
        XCTAssertEqual(WorktreeOps.baseBranch(repo: repo), "main")
        XCTAssertTrue(try WorktreeOps.commitAll(wt, message: "add f"))
        XCTAssertFalse(try WorktreeOps.commitAll(wt, message: "nothing"))
        XCTAssertThrowsError(try WorktreeOps.commitAll(wt, message: "  "))
        XCTAssertEqual(WorktreeOps.unpushedCount(wt, base: "main"), 1)
        XCTAssertThrowsError(try WorktreeOps.push(wt, branch: "ct/a"), "no remote")
        try "x".write(toFile: wt + "/g.txt", atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try WorktreeOps.remove(repo: repo, worktree: wt, force: false), "dirty")
        try WorktreeOps.remove(repo: repo, worktree: wt, force: true)
        XCTAssertFalse(FileManager.default.fileExists(atPath: wt))
        XCTAssertTrue(Git.run(["rev-parse", "--verify", "ct/a"], cwd: repo).ok, "branch kept")
    }
}
