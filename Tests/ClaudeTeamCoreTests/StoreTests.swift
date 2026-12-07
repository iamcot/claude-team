import XCTest
@testable import ClaudeTeamCore

final class StoreTests: XCTestCase {
    private func makeDB() throws -> Database {
        let db = try Database(path: ":memory:")
        try db.migrate(Schema.migrations)
        return db
    }

    func testMigrationVersionAndIdempotent() throws {
        let db = try makeDB()
        XCTAssertEqual(try db.schemaVersion(), Schema.migrations.count)
        try db.migrate(Schema.migrations)
        XCTAssertEqual(try db.schemaVersion(), Schema.migrations.count)
    }

    func testMigrationRollbackOnFailure() throws {
        let db = try Database(path: ":memory:")
        XCTAssertThrowsError(try db.migrate([["CREATE TABLE a (x INTEGER)", "NOT SQL"]]))
        XCTAssertEqual(try db.schemaVersion(), 0)
        XCTAssertTrue(try db.query("SELECT name FROM sqlite_master WHERE name = 'a'").isEmpty)
    }

    func testFileDatabaseUsesWAL() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ct-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let db = try openAppDatabase(path: dir.appendingPathComponent("app.db").path)
        let mode = try db.query("PRAGMA journal_mode").first?.string("journal_mode")
        XCTAssertEqual(mode, "wal")
    }

    func testProjectCRUD() throws {
        let db = try makeDB()
        let store = ProjectStore(db: db)
        let p = Project(name: "A", folder: "/tmp/a")
        try store.insert(p)
        XCTAssertEqual(try store.get(id: p.id)?.name, "A")
        try store.rename(id: p.id, name: "B")
        try store.setOrchestratorSession(id: p.id, sessionId: "sess-1")
        try store.setModel(id: p.id, model: "opus")
        let got = try XCTUnwrap(try store.get(id: p.id))
        XCTAssertEqual(got.name, "B")
        XCTAssertEqual(got.orchestratorSessionId, "sess-1")
        XCTAssertEqual(got.model, "opus")
        XCTAssertEqual(try store.list().count, 1)
        try store.delete(id: p.id)
        XCTAssertNil(try store.get(id: p.id))
    }

    func testEachWriteTouchesOneRow() throws {
        let db = try makeDB()
        let projects = ProjectStore(db: db)
        let p1 = Project(name: "A", folder: "/a"), p2 = Project(name: "B", folder: "/b")
        try projects.insert(p1); try projects.insert(p2)
        try projects.rename(id: p1.id, name: "A2")
        XCTAssertEqual(db.changes, 1)
        XCTAssertEqual(try projects.get(id: p2.id)?.name, "B")
    }

    func testThreadCRUDAndStatus() throws {
        let db = try makeDB()
        let projects = ProjectStore(db: db), threads = ThreadStore(db: db)
        let p = Project(name: "A", folder: "/a")
        try projects.insert(p)
        let t = ChatThread(projectId: p.id, title: "Sửa bug", mode: .code)
        try threads.insert(t)
        XCTAssertEqual(try threads.get(id: t.id)?.status, .queued)

        try threads.setStatus(id: t.id, status: .running)
        try threads.setSession(id: t.id, sessionId: "s1")
        try threads.setWorktree(id: t.id, path: "/a/.claude-team/worktrees/x", branch: "claude-team/x")
        try threads.setLastSummary(id: t.id, summary: "xong")
        var got = try XCTUnwrap(try threads.get(id: t.id))
        XCTAssertEqual(got.status, .running)
        XCTAssertEqual(got.sessionId, "s1")
        XCTAssertEqual(got.branch, "claude-team/x")
        XCTAssertEqual(got.lastSummary, "xong")
        XCTAssertNil(got.resolvedAt)

        try threads.setStatus(id: t.id, status: .done)
        got = try XCTUnwrap(try threads.get(id: t.id))
        XCTAssertNotNil(got.resolvedAt)
        try threads.setStatus(id: t.id, status: .reviewReady)
        XCTAssertNil(try threads.get(id: t.id)?.resolvedAt)

        let t2 = ChatThread(projectId: p.id, title: "Viết test", mode: .research, status: .needsYou)
        try threads.insert(t2)
        XCTAssertEqual(try threads.list(projectId: p.id).count, 2)
        XCTAssertEqual(try threads.list(projectId: p.id, status: .needsYou).map(\.id), [t2.id])
    }

    func testThreadEventsAndCascadeDelete() throws {
        let db = try makeDB()
        let projects = ProjectStore(db: db), threads = ThreadStore(db: db), perms = PermissionStore(db: db)
        let p = Project(name: "A", folder: "/a")
        try projects.insert(p)
        let t = ChatThread(projectId: p.id, title: "T")
        try threads.insert(t)
        try threads.appendEvent(threadId: t.id, kind: .spawn, payloadJSON: #"{"mode":"code"}"#)
        try threads.appendEvent(threadId: t.id, kind: .statusChange, payloadJSON: #"{"to":"running"}"#)
        let ev = try threads.events(threadId: t.id)
        XCTAssertEqual(ev.map(\.kind), [.spawn, .statusChange])
        try perms.set(projectId: p.id, toolPattern: "Bash(git)", decision: .allow)

        try projects.delete(id: p.id)
        XCTAssertNil(try threads.get(id: t.id))
        XCTAssertTrue(try threads.events(threadId: t.id).isEmpty)
        XCTAssertTrue(try perms.list(projectId: p.id).isEmpty)
    }

    func testInvalidStatusRejectedByDB() throws {
        let db = try makeDB()
        try ProjectStore(db: db).insert(Project(id: "p", name: "A", folder: "/a"))
        XCTAssertThrowsError(try db.execute(
            "INSERT INTO threads (id, project_id, title, mode, status, created_at, updated_at) VALUES ('t','p','x','code','bogus',0,0)"))
    }

    func testPermissionsUpsert() throws {
        let db = try makeDB()
        try ProjectStore(db: db).insert(Project(id: "p", name: "A", folder: "/a"))
        let perms = PermissionStore(db: db)
        XCTAssertNil(try perms.decision(projectId: "p", toolPattern: "Bash(git)"))
        try perms.set(projectId: "p", toolPattern: "Bash(git)", decision: .allow)
        try perms.set(projectId: "p", toolPattern: "Bash(git)", decision: .deny)
        XCTAssertEqual(try perms.decision(projectId: "p", toolPattern: "Bash(git)"), .deny)
        XCTAssertEqual(try perms.list(projectId: "p").count, 1)
        try perms.remove(projectId: "p", toolPattern: "Bash(git)")
        XCTAssertNil(try perms.decision(projectId: "p", toolPattern: "Bash(git)"))
    }
}
