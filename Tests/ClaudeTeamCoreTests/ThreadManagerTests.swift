import XCTest
@testable import ClaudeTeamCore

/// ThreadManager với claude giả (không MCP): spawn tạo worktree, chạy, báo về orchestrator.
@MainActor
final class ThreadManagerTests: XCTestCase {
    static let fixture = ChatSessionTests.fixture

    var home: URL!
    var repo: URL!

    override func setUp() async throws {
        home = FileManager.default.temporaryDirectory.appendingPathComponent("ctm-" + UUID().uuidString)
        repo = home.appendingPathComponent("repo")
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        for args in [["init", "-q", "-b", "main"], ["-c", "user.email=t@t", "-c", "user.name=t",
                                                    "commit", "-q", "--allow-empty", "-m", "init"]] {
            let r = Git.run(args, cwd: repo.path)
            try XCTSkipUnless(r.ok, "git không chạy được: \(r.err)")
        }
    }

    override func tearDown() async throws {
        if let home { try? FileManager.default.removeItem(at: home) }
    }

    private func makeDB() throws -> Database {
        let db = try Database(path: ":memory:")
        try db.migrate(Schema.migrations)
        try ProjectStore(db: db).insert(Project(id: "p1", name: "demo", folder: repo.path))
        return db
    }

    private func makeManager(db existing: Database? = nil) throws -> ThreadManager {
        let db = try existing ?? makeDB()
        let project = Project(id: "p1", name: "demo", folder: repo.path)
        let homePath = home.path
        return ThreadManager(project: project, store: ThreadStore(db: db), directory: ThreadDirectory()) { t, model in
            var c = SessionConfig(executable: "/usr/bin/env", cwd: t.worktreePath ?? project.folder)
            c.launchPrefix = ["python3", Self.fixture]
            c.model = model
            c.environment = ["HOME": homePath]
            return c
        }
    }

    private func waitUntil(_ timeout: TimeInterval = 15, _ cond: () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if cond() { return true }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        return cond()
    }

    func testSlug() {
        XCTAssertEqual(Git.slug("Sửa lỗi đăng nhập!"), "sua-loi-dang-nhap")
        XCTAssertEqual(Git.slug("  --Hello   World--  "), "hello-world")
    }

    func testSpawnCodeThreadCreatesWorktreeAndReports() async throws {
        let m = try makeManager()
        var reports: [[String: String]] = []
        m.onReport = { _, attrs, _ in reports.append(attrs) }
        let r = m.spawn(["title": "Fix login", "prompt": "Reply with exactly: DONE-1", "mode": "work", "isolated": true])
        guard case .success(let v) = r, let id = v["thread_id"]?.stringValue else { return XCTFail("spawn lỗi: \(r)") }
        let t = try XCTUnwrap(m.thread(id))
        let wt = try XCTUnwrap(t.worktreePath)
        XCTAssertTrue(FileManager.default.fileExists(atPath: wt))
        XCTAssertTrue(t.branch?.hasPrefix("claude-team/fix-login-") ?? false)
        let ok = await waitUntil { m.thread(id)?.status == .reviewReady }
        XCTAssertTrue(ok, "status: \(String(describing: m.thread(id)?.status))")
        XCTAssertEqual(reports.first?["id"], id)
        m.markDone(id)
        XCTAssertEqual(m.thread(id)?.status, .done)
        m.stopAll()
    }

    func testWorkThreadDefaultsToProjectFolderInGitRepo() async throws {
        let m = try makeManager()
        let r = m.spawn(["title": "Edit readme", "prompt": "Reply with exactly: OK", "mode": "work"])
        guard case .success(let v) = r, let id = v["thread_id"]?.stringValue else { return XCTFail("spawn lỗi: \(r)") }
        XCTAssertNil(m.thread(id)?.worktreePath)
        XCTAssertNil(m.thread(id)?.branch)
        m.stopAll()
    }

    func testWorkThreadWithoutGitUsesProjectFolder() async throws {
        try FileManager.default.removeItem(at: repo.appendingPathComponent(".git"))
        let m = try makeManager()
        let r = m.spawn(["title": "Write summary", "prompt": "Reply with exactly: OK", "mode": "work"])
        guard case .success(let v) = r, let id = v["thread_id"]?.stringValue else { return XCTFail("spawn lỗi: \(r)") }
        XCTAssertNil(m.thread(id)?.worktreePath)
        XCTAssertEqual(v["mode"]?.stringValue, "work")
        m.stopAll()
    }

    /// A work thread whose first turn is only a short announcement (no tool) is nudged once, and only the
    /// turn after the nudge is reported.
    func testAnnouncementOnlyFirstTurnIsNudgedNotReported() async throws {
        let m = try makeManager()
        var reports: [[String: String]] = []
        m.onReport = { _, attrs, _ in reports.append(attrs) }
        let r = m.spawn(["title": "Write poem", "prompt": "Reply with exactly: Sure,-starting-now!", "mode": "work"])
        guard case .success(let v) = r, let id = v["thread_id"]?.stringValue else { return XCTFail("spawn lỗi: \(r)") }
        let ok = await waitUntil { m.thread(id)?.status == .reviewReady }
        XCTAssertTrue(ok, "status: \(String(describing: m.thread(id)?.status))")
        XCTAssertEqual(reports.count, 1)
        let users = m.existingSession(for: id)?.items.filter { $0.kind == .user }.map(\.text) ?? []
        XCTAssertEqual(users.count, 2)
        XCTAssertTrue(users.last?.hasPrefix("[from app]") ?? false)
        m.stopAll()
    }

    func testResearchThreadIsNotNudged() async throws {
        let m = try makeManager()
        var reports = 0
        m.onReport = { _, _, _ in reports += 1 }
        let r = m.spawn(["title": "Look", "prompt": "Reply with exactly: found", "mode": "research"])
        guard case .success(let v) = r, let id = v["thread_id"]?.stringValue else { return XCTFail("spawn lỗi: \(r)") }
        let ok = await waitUntil { m.thread(id)?.status == .reviewReady }
        XCTAssertTrue(ok)
        XCTAssertEqual(reports, 1)
        XCTAssertEqual(m.existingSession(for: id)?.items.filter { $0.kind == .user }.count, 1)
        m.stopAll()
    }

    func testIdleStopKeepsSessionAndNextMessageResumes() async throws {
        let m = try makeManager()
        m.idleTimeout = 0.3
        var reports = 0
        m.onReport = { _, _, _ in reports += 1 }
        let r = m.spawn(["title": "Look", "prompt": "Reply with exactly: one", "mode": "research"])
        guard case .success(let v) = r, let id = v["thread_id"]?.stringValue else { return XCTFail("spawn lỗi: \(r)") }
        let stopped = await waitUntil { m.existingSession(for: id)?.state == .stopped }
        XCTAssertTrue(stopped, "state: \(String(describing: m.existingSession(for: id)?.state))")
        XCTAssertEqual(m.thread(id)?.status, .reviewReady)
        XCTAssertNotNil(m.thread(id)?.sessionId)
        _ = m.message(["thread_id": .string(id), "text": "Reply with exactly: two"])
        let again = await waitUntil { reports == 2 && m.thread(id)?.status == .reviewReady }
        XCTAssertTrue(again)
        XCTAssertEqual(m.existingSession(for: id)?.lastAssistantText, "two")
        m.stopAll()
    }

    func testInterruptedThreadsAfterRestartCanRetry() async throws {
        let db = try makeDB()
        let m1 = try makeManager(db: db)
        m1.maxRunning = 1
        let r = m1.spawn(["title": "A", "prompt": "Reply with exactly: a", "mode": "research"])
        guard case .success(let v) = r, let id = v["thread_id"]?.stringValue else { return XCTFail("spawn lỗi: \(r)") }
        let ok = await waitUntil { m1.thread(id)?.status == .reviewReady && m1.thread(id)?.sessionId != nil }
        XCTAssertTrue(ok)
        // Simulate the app quitting mid-turn, with another thread still queued.
        let store = ThreadStore(db: db)
        try store.setStatus(id: id, status: .running)
        let queued = ChatThread(id: "q1", projectId: "p1", title: "Q", mode: .research, status: .queued)
        try store.insert(queued)
        m1.stopAll()

        let m2 = try makeManager(db: db)
        XCTAssertEqual(m2.thread(id)?.status, .failed)
        XCTAssertEqual(m2.thread("q1")?.status, .failed)
        XCTAssertEqual(m2.interruptedIds, [id])
        XCTAssertFalse(m2.retry("q1"), "no session: nothing to resume")
        XCTAssertTrue(m2.retry(id))
        let resumed = await waitUntil { m2.thread(id)?.status == .reviewReady }
        XCTAssertTrue(resumed)
        XCTAssertEqual(m2.existingSession(for: id)?.items.last(where: { $0.kind == .user })?.text,
                       ThreadManager.retryMessage.trimmingCharacters(in: .whitespacesAndNewlines))
        XCTAssertTrue(m2.interruptedIds.isEmpty)
        m2.stopAll()
    }

    func testExternalToolsQuoting() {
        XCTAssertEqual(ExternalTools.shellQuote("it's"), #"'it'\''s'"#)
        XCTAssertEqual(ExternalTools.resumeCommand(cwd: "/a b", claudePath: "/bin/claude", sessionId: "s1"),
                       "cd '/a b' && '/bin/claude' --resume 's1'")
        XCTAssertEqual(ExternalTools.appleScriptString(#"say "hi" \ ok"#), #""say \"hi\" \\ ok""#)
        XCTAssertTrue(ExternalTools.terminalScript(command: "ls").contains(#"do script "ls""#))
        XCTAssertEqual(ExternalTools.vsCodeCLI { $0 == "/opt/homebrew/bin/code" }, "/opt/homebrew/bin/code")
        XCTAssertNil(ExternalTools.vsCodeCLI { _ in false })
        XCTAssertEqual(ExternalTools.vsCodeURL(path: "/My Docs/x")?.absoluteString, "vscode://file/My%20Docs/x")
    }

    /// A thread that calls `report` during its turn is not reported a second time when the turn ends.
    func testReportDuringTurnIsNotDuplicated() async throws {
        let m = try makeManager()
        var reports: [String] = []
        m.onReport = { _, attrs, _ in reports.append(attrs["status"] ?? "") }
        let r = m.spawn(["title": "Joke", "prompt": "SLOW then reply", "mode": "research"])
        guard case .success(let v) = r, let id = v["thread_id"]?.stringValue else { return XCTFail("spawn lỗi: \(r)") }
        _ = m.report(from: id, ["summary": "Here is the joke", "status": "done"])
        let ok = await waitUntil { m.existingSession(for: id)?.isBusy == false && m.thread(id)?.status == .reviewReady
            && m.existingSession(for: id)?.lastAssistantText.isEmpty == false }
        XCTAssertTrue(ok)
        try? await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(reports, ["done"])
        XCTAssertEqual(m.thread(id)?.lastSummary, "Here is the joke")
        m.stopAll()
    }

    /// The user typing in the thread is not reported to the orchestrator; orchestrator messages are.
    func testUserSteeringIsNotReported() async throws {
        let m = try makeManager()
        var reports = 0
        m.onReport = { _, _, _ in reports += 1 }
        let r = m.spawn(["title": "Look", "prompt": "Reply with exactly: one", "mode": "research"])
        guard case .success(let v) = r, let id = v["thread_id"]?.stringValue else { return XCTFail("spawn lỗi: \(r)") }
        let first = await waitUntil { reports == 1 && m.existingSession(for: id)?.isBusy == false }
        XCTAssertTrue(first)
        m.existingSession(for: id)?.send("Reply with exactly: mine")
        let answered = await waitUntil { m.existingSession(for: id)?.lastAssistantText == "mine" && m.thread(id)?.status == .reviewReady }
        XCTAssertTrue(answered)
        try? await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(reports, 1)
        XCTAssertEqual(m.thread(id)?.lastSummary, "mine")
        m.stopAll()
    }

    func testQueueLimit() async throws {
        let m = try makeManager()
        m.maxRunning = 1
        _ = m.spawn(["title": "A", "prompt": "SLOW 2", "mode": "research"])
        _ = m.spawn(["title": "B", "prompt": "Reply with exactly: B", "mode": "research"])
        XCTAssertEqual(m.threads.map(\.status), [.running, .queued])
        m.stopAll()
    }
}
