import XCTest
@testable import ClaudeTeamCore

final class TranscriptLoaderTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ct-tr-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    private let sample = """
    {"type":"queue-operation","operation":"enqueue"}
    {"type":"user","timestamp":"2026-12-07T10:00:00.000Z","message":{"role":"user","content":"[now 2026-12-07T17:00:00+07:00 Mon Asia/Ho_Chi_Minh]\\nXin chào"}}
    {"type":"assistant","timestamp":"2026-12-07T10:00:01.000Z","message":{"role":"assistant","content":[{"type":"text","text":"Chào bạn"}]}}
    {"type":"assistant","message":{"role":"assistant","content":[{"type":"tool_use","id":"tu1","name":"Bash","input":{"command":"ls"}}]}}
    {"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"tu1","content":"a.txt"}]}}
    this line is not json
    {"type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":"Có a.txt"}]}}
    {"type":"user","isMeta":true,"message":{"role":"user","content":"meta"}}
    {"type":"user","message":{"role":"user","content":[{"type":"text","text":"[thread-report id=t1 title=\\"Sửa bug A\\" status=review_ready]\\nĐã sửa xong"}]}}
    {"type":"user","message":{"role":"user","content":"[handoff]\\nTóm tắt hôm qua\\n[/handoff]"}}
    {"type":"user","message":{"role":"user","content":"Tiếp tục"}}
    """

    func testParse() throws {
        let entries = TranscriptLoader.parse(data: Data(sample.utf8))
        XCTAssertEqual(entries.map(\.role), [.user, .assistant, .threadReport, .handoff, .user])

        XCTAssertEqual(entries[0].text, "Xin chào") // dòng [now …] đã bị bỏ
        XCTAssertNotNil(entries[0].timestamp)

        // Ba dòng assistant liền kề (bị tool_result chen giữa) vẫn tách theo lượt; text và tool gộp được.
        XCTAssertEqual(entries[1].text, "Chào bạn\nCó a.txt")
        XCTAssertEqual(entries[1].toolUses.map(\.name), ["Bash"])
        XCTAssertEqual(entries[1].toolUses.first?.inputJSON, #"{"command":"ls"}"#)

        XCTAssertEqual(entries[2].text, "Đã sửa xong")
        XCTAssertEqual(entries[2].attributes["id"], "t1")
        XCTAssertEqual(entries[2].attributes["title"], "Sửa bug A")
        XCTAssertEqual(entries[2].attributes["status"], "review_ready")

        XCTAssertEqual(entries[3].text, "Tóm tắt hôm qua")
        XCTAssertEqual(entries[4].text, "Tiếp tục")
    }

    func testEncodeCwd() {
        XCTAssertEqual(TranscriptLoader.encodeCwd("/Users/me/.deskbuddy/work space"), "-Users-me--deskbuddy-work-space")
    }

    func testFindAndLoadBySessionId() throws {
        let dir = root.appendingPathComponent("-Users-me-proj")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data(sample.utf8).write(to: dir.appendingPathComponent("abc-123.jsonl"))
        let other = root.appendingPathComponent("-Users-me-other")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)

        XCTAssertEqual(TranscriptLoader.find(sessionId: "abc-123", projectsRoot: root)?.lastPathComponent, "abc-123.jsonl")
        XCTAssertEqual(TranscriptLoader.load(sessionId: "abc-123", projectsRoot: root).count, 5)
        XCTAssertNil(TranscriptLoader.find(sessionId: "nope", projectsRoot: root))
        XCTAssertNil(TranscriptLoader.find(sessionId: "../abc-123", projectsRoot: root))
        XCTAssertTrue(TranscriptLoader.load(sessionId: "nope", projectsRoot: root).isEmpty)
    }

    func testVeryLongLine() {
        let big = String(repeating: "x", count: 2_000_000)
        let line = #"{"type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":"\#(big)"}]}}"#
        let entries = TranscriptLoader.parse(data: Data(line.utf8))
        XCTAssertEqual(entries.first?.text.count, 2_000_000)
    }
}
