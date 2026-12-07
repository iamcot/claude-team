import XCTest
@testable import ClaudeTeamCore

final class CodeWorkspaceTests: XCTestCase {
    var dir: URL!

    override func setUp() async throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("cw-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("src"), withIntermediateDirectories: true)
        try "hello\n".write(to: dir.appendingPathComponent("src/a.txt"), atomically: true, encoding: .utf8)
    }

    override func tearDown() async throws {
        if let dir { try? FileManager.default.removeItem(at: dir) }
    }

    func testResolveRefusesEscapes() throws {
        let ws = CodeWorkspace(root: dir.path)
        XCTAssertNoThrow(try ws.resolve("src/a.txt"))
        XCTAssertNoThrow(try ws.resolve("src/new/file.txt"))
        XCTAssertThrowsError(try ws.resolve("../x"))
        XCTAssertThrowsError(try ws.resolve("src/../../x"))
        let outside = FileManager.default.temporaryDirectory.appendingPathComponent("cw-out-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: outside) }
        try FileManager.default.createSymbolicLink(at: dir.appendingPathComponent("link"), withDestinationURL: outside)
        XCTAssertThrowsError(try ws.resolve("link/secret.txt"))
    }

    func testOpenSaveConflict() throws {
        let ws = CodeWorkspace(root: dir.path)
        let doc = try ws.open("src/a.txt")
        XCTAssertEqual(doc.content, "hello\n")
        guard case .saved(let h1) = try ws.save("src/a.txt", content: "v2\n", baseHash: doc.hash) else { return XCTFail() }
        // Saving again with the old hash: the file changed since → conflict, nothing written.
        XCTAssertEqual(try ws.save("src/a.txt", content: "v3\n", baseHash: doc.hash), .conflict(currentHash: h1))
        XCTAssertEqual(try ws.open("src/a.txt").content, "v2\n")
        XCTAssertEqual(try ws.save("src/a.txt", content: "v3\n", baseHash: doc.hash, force: true),
                       .saved(hash: CodeWorkspace.hash(Data("v3\n".utf8))))
        // New file: base nil.
        XCTAssertEqual(try ws.save("src/b.txt", content: "b", baseHash: nil), .saved(hash: CodeWorkspace.hash(Data("b".utf8))))
        XCTAssertEqual(try ws.list("src").map(\.path), ["src/a.txt", "src/b.txt"])
    }

    func testParseNameStatus() {
        XCTAssertEqual(CodeWorkspace.parseNameStatus("M\tsrc/a.txt\nR100\told.txt\tnew.txt\nD\tgone.md\n"), [
            .init(status: "M", path: "src/a.txt"), .init(status: "R", path: "new.txt"), .init(status: "D", path: "gone.md"),
        ])
    }

    func testChangesAndDiffAgainstBase() throws {
        for args in [["init", "-q", "-b", "main"], ["add", "."],
                     ["-c", "user.email=t@t", "-c", "user.name=t", "commit", "-q", "-m", "init"]] {
            let r = Git.run(args, cwd: dir.path)
            try XCTSkipUnless(r.ok, "git: \(r.err)")
        }
        try "changed\n".write(to: dir.appendingPathComponent("src/a.txt"), atomically: true, encoding: .utf8)
        try "new\n".write(to: dir.appendingPathComponent("src/c.txt"), atomically: true, encoding: .utf8)
        let bridge = CodeBridge(root: dir.path)
        guard case .success(let ch) = bridge.handle(op: "changes", args: [:]) else { return XCTFail() }
        let files = ch["files"]?.arrayValue?.map { "\($0["status"]?.stringValue ?? "") \($0["path"]?.stringValue ?? "")" }
        XCTAssertEqual(files, ["M src/a.txt", "? src/c.txt"])
        guard case .success(let d) = bridge.handle(op: "diff", args: ["path": "src/a.txt"]) else { return XCTFail() }
        XCTAssertEqual(d["original"]?.stringValue, "hello\n")
        XCTAssertEqual(d["content"]?.stringValue, "changed\n")
        guard case .failure = bridge.handle(op: "open", args: ["path": "../etc/passwd"]) else { return XCTFail() }
    }
}

final class FileOpsTests: XCTestCase {
    func testCreateRenameValidate() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("fo-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let folder = try FileOps.createFolder(named: "src", in: dir)
        let file = try FileOps.createFile(named: " a.txt ", in: folder)
        XCTAssertEqual(file.lastPathComponent, "a.txt")
        XCTAssertThrowsError(try FileOps.createFile(named: "a.txt", in: folder)) { XCTAssertEqual($0 as? FileOps.Failure, .exists("a.txt")) }
        XCTAssertThrowsError(try FileOps.createFile(named: "../x", in: folder))
        XCTAssertThrowsError(try FileOps.createFolder(named: "", in: folder))
        let renamed = try FileOps.rename(file, to: "b.txt")
        XCTAssertTrue(FileManager.default.fileExists(atPath: renamed.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        XCTAssertEqual(FileTree.children(of: folder).map(\.name), ["b.txt"])
    }
}
