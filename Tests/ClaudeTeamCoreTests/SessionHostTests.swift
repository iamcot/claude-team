import XCTest
@testable import ClaudeTeamCore

/// Gom event/trạng thái từ callback (chạy trên queue khác).
final class Collector: @unchecked Sendable {
    private let lock = NSLock()
    private var _events: [StreamEvent] = []
    private var _states: [SessionState] = []

    func add(_ e: StreamEvent) { lock.lock(); _events.append(e); lock.unlock() }
    func add(_ s: SessionState) { lock.lock(); _states.append(s); lock.unlock() }
    var events: [StreamEvent] { lock.lock(); defer { lock.unlock() }; return _events }
    var states: [SessionState] { lock.lock(); defer { lock.unlock() }; return _states }
    var results: [ResultEvent] {
        events.compactMap { if case .result(let r) = $0 { return r } else { return nil } }
    }
}

final class SessionHostTests: XCTestCase {
    static let fixture = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Fixtures/fake_claude.py").path

    var home: URL!

    override func setUpWithError() throws {
        home = FileManager.default.temporaryDirectory.appendingPathComponent("ct-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    }

    func makeHost(resume: String? = nil) -> (SessionHost, Collector) {
        var c = SessionConfig(executable: "/usr/bin/env", cwd: home.path)
        c.launchPrefix = ["python3", Self.fixture]
        c.environment = ["HOME": home.path]
        c.resume = resume
        let host = SessionHost(config: c)
        let col = Collector()
        host.onEvent = { col.add($0) }
        host.onStateChange = { col.add($0) }
        return (host, col)
    }

    func waitUntil(_ timeout: TimeInterval = 15, _ cond: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if cond() { return true }
            usleep(20_000)
        }
        return cond()
    }

    func testQueuedTurnsRunInOrder() throws {
        let (host, col) = makeHost()
        try host.start()
        try host.send("Reply with exactly: one")
        try host.send("Reply with exactly: two")
        try host.send("What were your two previous replies?")
        XCTAssertTrue(waitUntil { col.results.count == 3 }, "\(col.events)")
        XCTAssertEqual(col.results.map(\.text), ["one", "two", "one two"])
        XCTAssertTrue(waitUntil { host.state == .idle })
        XCTAssertNotNil(host.sessionId)
        XCTAssertEqual(host.usage.cacheReadInputTokens, 2700)
        XCTAssertNotNil(host.initInfo)
        host.stop(grace: 2)
        XCTAssertTrue(waitUntil { host.state == .stopped }, "\(host.state)")
    }

    func testSendWhenNotRunningThrows() {
        let (host, _) = makeHost()
        XCTAssertThrowsError(try host.send("x")) { XCTAssertEqual($0 as? SessionError, .notRunning) }
    }

    func testResumeKeepsHistory() throws {
        let (h1, c1) = makeHost()
        try h1.start()
        try h1.send("Remember this code word: zebra42. Reply with exactly: ok")
        XCTAssertTrue(waitUntil { c1.results.count == 1 })
        let sid = try XCTUnwrap(h1.sessionId)
        h1.stop(grace: 2)
        XCTAssertTrue(waitUntil { h1.state == .stopped })

        let (h2, c2) = makeHost(resume: sid)
        try h2.start()
        try h2.send("What was the code word?")
        XCTAssertTrue(waitUntil { c2.results.count == 1 })
        XCTAssertEqual(c2.results.first?.text, "zebra42")
        XCTAssertEqual(h2.sessionId, sid)
        h2.stop(grace: 2)
    }

    func testResumeNotFound() throws {
        let (host, _) = makeHost(resume: "00000000-0000-0000-0000-000000000000")
        try host.start()
        XCTAssertTrue(waitUntil {
            host.state == .failed(.resumeNotFound(sessionId: "00000000-0000-0000-0000-000000000000"))
        }, "\(host.state)")
    }

    func testCrashThenRestartResumes() throws {
        let (host, col) = makeHost()
        try host.start()
        try host.send("Remember this code word: kiwi7. Reply with exactly: ok")
        XCTAssertTrue(waitUntil { col.results.count == 1 })
        try host.send("CRASH")
        XCTAssertTrue(waitUntil {
            if case .failed(.exited(let code, _)) = host.state { return code == 3 }
            return false
        }, "\(host.state)")
        XCTAssertThrowsError(try host.send("x"))

        try host.restart()
        try host.send("What was the code word?")
        XCTAssertTrue(waitUntil { col.results.count == 2 }, "\(col.events)")
        XCTAssertEqual(col.results.last?.text, "kiwi7")
        host.stop(grace: 2)
    }

    func testInterruptDropsQueue() throws {
        let (host, col) = makeHost()
        try host.start()
        try host.send("SLOW Reply with exactly: slow")
        try host.send("Reply with exactly: queued")
        XCTAssertEqual(host.pendingCount, 1)
        XCTAssertEqual(try host.interrupt(), 1)
        XCTAssertEqual(host.pendingCount, 0)
        XCTAssertTrue(waitUntil {
            col.events.contains { if case .controlResponse = $0 { return true } else { return false } }
        })
        XCTAssertTrue(waitUntil { host.state == .idle })
        XCTAssertEqual(col.results.map(\.text), ["slow"])
        host.stop(grace: 2)
    }

    func testRestartWhileRunningThrows() throws {
        let (host, _) = makeHost()
        try host.start()
        XCTAssertThrowsError(try host.restart()) { XCTAssertEqual($0 as? SessionError, .alreadyRunning) }
        host.stop(grace: 2)
    }
}
