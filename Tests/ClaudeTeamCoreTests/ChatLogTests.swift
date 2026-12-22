import XCTest
@testable import ClaudeTeamCore

final class ChatLogTests: XCTestCase {
    private func ev(_ json: String) -> StreamEvent {
        guard let e = StreamEvent.parse(line: json) else { XCTFail("parse \(json)"); return .other(type: "", subtype: nil, raw: .null) }
        return e
    }

    func testStreamingDeltasThenAssistantDoesNotDuplicate() {
        var log = ChatLog()
        log.appendUser("hi")
        log.apply(.streamDelta(text: "Xin ", parentToolUseId: nil))
        log.apply(.streamDelta(text: "chào", parentToolUseId: nil))
        log.apply(ev(#"{"type":"assistant","message":{"content":[{"type":"text","text":"Xin chào"}]}}"#))
        XCTAssertEqual(log.items.count, 2)
        XCTAssertEqual(log.items[1].kind, .assistant)
        XCTAssertEqual(log.items[1].text, "Xin chào")
        XCTAssertTrue(log.items[1].streaming)
        log.apply(ev(#"{"type":"result","subtype":"success","is_error":false,"result":"Xin chào"}"#))
        XCTAssertFalse(log.items[1].streaming)
        XCTAssertEqual(log.items.count, 2)
    }

    /// A thread report arriving mid-turn must not cut the streaming orchestrator message in two (nor duplicate it).
    func testReportMidTurnKeepsAssistantMessageWhole() {
        var log = ChatLog()
        log.appendUser("go")
        log.apply(.streamDelta(text: "Thread A is ", parentToolUseId: nil))
        log.appendReport(body: "done", attributes: ["id": "a", "title": "A", "status": "review_ready"])
        log.apply(.streamDelta(text: "working.", parentToolUseId: nil))
        log.apply(ev(#"{"type":"assistant","message":{"content":[{"type":"text","text":"Thread A is working."}]}}"#))
        log.apply(ev(#"{"type":"result","subtype":"success","is_error":false,"result":"Thread A is working."}"#))
        XCTAssertEqual(log.items.map(\.kind), [.user, .assistant, .threadReport])
        XCTAssertEqual(log.items[1].text, "Thread A is working.")
        XCTAssertFalse(log.items[1].streaming)
    }

    func testAttachmentsComposeSplitAndLog() throws {
        let msg = Attachments.compose("look at these", paths: ["/tmp/a b.png", "/tmp/c.pdf"])
        let (text, paths) = Attachments.split(msg)
        XCTAssertEqual(text, "look at these")
        XCTAssertEqual(paths, ["/tmp/a b.png", "/tmp/c.pdf"])
        XCTAssertEqual(Attachments.split("plain").paths, [])
        var log = ChatLog()
        log.appendUser(msg)
        XCTAssertEqual(log.items[0].text, "look at these")
        XCTAssertEqual(log.items[0].attachments.count, 2)
        XCTAssertTrue(Attachments.isImage("/x/Y.PNG"))

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("att-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let src = dir.appendingPathComponent("note.txt")
        try "hi".write(to: src, atomically: true, encoding: .utf8)
        let stashed = Attachments.stash([src, src], store: dir.appendingPathComponent("store"))
        XCTAssertEqual(stashed.map { ($0 as NSString).lastPathComponent }, ["note.txt", "note 2.txt"])
        XCTAssertEqual(try String(contentsOfFile: stashed[1], encoding: .utf8), "hi")
    }

    func testPathsAndImagesInText() {
        let t = "Saved to /Users/me/Desktop/hello.png. See https://x.com/a/b.png and `~/notes/a.md`, or a/b.png."
        let p = Attachments.paths(in: t)
        XCTAssertEqual(p.first, "/Users/me/Desktop/hello.png")
        XCTAssertTrue(p.contains((("~/notes/a.md") as NSString).expandingTildeInPath))
        XCTAssertFalse(p.contains { $0.contains("x.com") || $0 == "/b.png" })
        let calls = [ToolCallItem(id: "1", name: "Read", summary: "/tmp/shot.jpg")]
        XCTAssertEqual(Attachments.images(text: t, toolCalls: calls), ["/Users/me/Desktop/hello.png", "/tmp/shot.jpg"])
    }

    func testToolUseAndResultAndSecondMessage() {
        var log = ChatLog()
        log.appendUser("list")
        log.apply(ev(#"{"type":"assistant","message":{"content":[{"type":"text","text":"Để xem."},{"type":"tool_use","id":"t1","name":"Bash","input":{"command":"ls -la"}}]}}"#))
        XCTAssertEqual(log.items[1].toolCalls, [ToolCallItem(id: "t1", name: "Bash", summary: "ls -la", status: .running)])
        log.apply(ev(#"{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"t1","content":"x","is_error":true}]}}"#))
        XCTAssertEqual(log.items[1].toolCalls.first?.status, .error)
        // Message sau, không có delta: nối với dòng trống.
        log.apply(ev(#"{"type":"assistant","message":{"content":[{"type":"text","text":"Xong."}]}}"#))
        // Text after tool calls starts a new message.
        XCTAssertEqual(log.items[1].text, "Để xem.")
        XCTAssertEqual(log.items[2].text, "Xong.")
        // Subagent bị bỏ qua.
        log.apply(.streamDelta(text: "sub", parentToolUseId: "t9"))
        XCTAssertEqual(log.items[2].text, "Xong.")
    }

    func testErrorResultAddsErrorItem() {
        var log = ChatLog()
        log.appendUser("x")
        log.apply(ev(#"{"type":"result","subtype":"success","is_error":true,"result":"Invalid API key"}"#))
        XCTAssertEqual(log.items.last?.kind, .error)
        XCTAssertEqual(log.items.last?.text, "Invalid API key")
    }

    func testPermissionCardResolve() {
        var log = ChatLog()
        let ask = PermissionAsk(threadId: "orch:p", toolName: "Bash", summary: "rm x", rules: [ToolRule(tool: "Bash", commandPrefix: "rm")])
        log.addPermission(ask)
        log.addPermission(ask)
        XCTAssertEqual(log.items.count, 1)
        log.resolvePermission(id: ask.id, outcome: .denied)
        XCTAssertEqual(log.items[0].permissionOutcome, .denied)
    }

    func testHistoryStripsRoleAndNow() {
        let raw = NowStamp.prefix(RoleBlock.wrap("Vai trò: orchestrator", text: "Câu hỏi đầu"))
        let log = ChatLog(history: [
            TranscriptEntry(role: .user, text: raw),
            TranscriptEntry(role: .assistant, text: "Trả lời",
                            toolUses: [TranscriptToolUse(id: "a", name: "Read", inputJSON: #"{"file_path":"/x"}"#)]),
        ])
        XCTAssertEqual(log.items.map(\.text), ["Câu hỏi đầu", "Trả lời"])
        XCTAssertEqual(log.items[1].toolCalls.first?.summary, "/x")
        XCTAssertEqual(RoleBlock.display("chỉ có chữ"), "chỉ có chữ")
    }

    func testMarkdownSegments() {
        let segs = MarkdownSegment.split("Trước\n```swift\nlet x = 1\n```\nSau\n```\nđang stream")
        XCTAssertEqual(segs.map(\.kind), [.text, .code, .text, .code])
        XCTAssertEqual(segs[1].content, "let x = 1")
        XCTAssertEqual(segs[1].language, "swift")
        XCTAssertEqual(segs[3].content, "đang stream")
    }

    func testMarkdownTable() {
        let text = "Kết quả:\n| Measure | Kết quả | Ghi chú |\n|---|:---:|---|\n| `INC_PAYMENTS` | Failed | a \\| b |\n| Z_DISCRIM | OK |\n\nSau bảng"
        let segs = MarkdownSegment.split(text)
        XCTAssertEqual(segs.map(\.kind), [.text, .table, .text])
        XCTAssertEqual(segs[1].rows.first, ["Measure", "Kết quả", "Ghi chú"])
        XCTAssertEqual(segs[1].rows[1], ["`INC_PAYMENTS`", "Failed", "a | b"])
        XCTAssertEqual(segs[1].rows[2], ["Z_DISCRIM", "OK", ""])
        XCTAssertEqual(segs[2].content, "Sau bảng")
        // Một dòng có | nhưng không có dòng phân cách: vẫn là chữ.
        XCTAssertEqual(MarkdownSegment.split("a | b\nc").map(\.kind), [.text])
    }

    func testToolSummary() {
        XCTAssertEqual(ToolSummary.displayName("mcp__claudeteam__spawn_thread"), "spawn_thread")
        XCTAssertEqual(ToolSummary.displayName("Read"), "Read")
        XCTAssertEqual(ToolSummary.summarize(name: "Bash", input: ["command": "a\nb"]), "a ⏎ b")
    }
}

final class FileTreeTests: XCTestCase {
    func testPreviewedFiles() {
        for p in ["/a/report.PDF", "b.docx", "c.xlsx", "d.jpeg"] { XCTAssertTrue(FilePreview.handles(p), p) }
        for p in ["a.swift", "b.md", "c.svg", "d.csv", "Makefile"] { XCTAssertFalse(FilePreview.handles(p), p) }
    }

    func testChildrenAndRead() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ft-\(UUID().uuidString)")
        let fm = FileManager.default
        try fm.createDirectory(at: dir.appendingPathComponent("src"), withIntermediateDirectories: true)
        try fm.createDirectory(at: dir.appendingPathComponent(".git"), withIntermediateDirectories: true)
        try fm.createDirectory(at: dir.appendingPathComponent("node_modules"), withIntermediateDirectories: true)
        try "b".write(to: dir.appendingPathComponent("b.txt"), atomically: true, encoding: .utf8)
        try "a".write(to: dir.appendingPathComponent("A.md"), atomically: true, encoding: .utf8)
        try Data([0x00, 0x01]).write(to: dir.appendingPathComponent("bin.dat"))
        defer { try? fm.removeItem(at: dir) }

        XCTAssertEqual(FileTree.children(of: dir).map(\.name), ["src", "A.md", "b.txt", "bin.dat"])
        XCTAssertEqual(FileTree.read(dir.appendingPathComponent("b.txt")), .text("b"))
        XCTAssertEqual(FileTree.read(dir.appendingPathComponent("bin.dat")), .binary)
        XCTAssertEqual(FileTree.read(dir.appendingPathComponent("b.txt"), limit: 0), .tooLarge(bytes: 1))
    }
}
