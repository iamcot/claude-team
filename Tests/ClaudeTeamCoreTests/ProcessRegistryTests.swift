import XCTest
@testable import ClaudeTeamCore

final class ProcessRegistryTests: XCTestCase {
    override func tearDown() { ProcessRegistry.directory = nil }

    /// A recorded process that looks like ours is stopped; a recorded pid of another program is left alone.
    func testReapStopsOnlyOurProcesses() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ct-pids-\(UUID().uuidString.prefix(8))")
        ProcessRegistry.directory = dir
        defer { try? FileManager.default.removeItem(at: dir) }

        let ours = Process()
        ours.executableURL = URL(fileURLWithPath: "/bin/sh")
        ours.arguments = ["-c", "sleep 30", "--output-format", "stream-json", "mcp__claudeteam__permission_prompt"]
        try ours.run()
        let other = Process()
        other.executableURL = URL(fileURLWithPath: "/bin/sleep")
        other.arguments = ["30"]
        try other.run()
        defer { if other.isRunning { other.terminate() } }

        ProcessRegistry.record(pid: ours.processIdentifier, tag: "thread-1")
        ProcessRegistry.record(pid: other.processIdentifier, tag: "thread-2")
        let reaped = ProcessRegistry.reapAll(wait: 2)
        XCTAssertEqual(reaped, ["thread-1"])
        ours.waitUntilExit()
        XCTAssertFalse(ours.isRunning)
        XCTAssertTrue(other.isRunning)
        XCTAssertTrue(((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).isEmpty)
    }
}
