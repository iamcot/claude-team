import XCTest
@testable import ClaudeTeamCore

final class FolderLinksTests: XCTestCase {
    var base: URL!
    var project: URL!
    var other: URL!
    let fm = FileManager.default

    override func setUp() async throws {
        base = fm.temporaryDirectory.appendingPathComponent("fl-" + UUID().uuidString).resolvingSymlinksInPath()
        project = base.appendingPathComponent("project")
        other = base.appendingPathComponent("elsewhere/docs")
        try fm.createDirectory(at: project.appendingPathComponent("src"), withIntermediateDirectories: true)
        try fm.createDirectory(at: other.appendingPathComponent("sub"), withIntermediateDirectories: true)
        try "hi".write(to: other.appendingPathComponent("sub/a.md"), atomically: true, encoding: .utf8)
        try "x".write(to: project.appendingPathComponent("src/x.txt"), atomically: true, encoding: .utf8)
    }

    override func tearDown() async throws {
        if let base { try? fm.removeItem(at: base) }
    }

    func testAddListBrowseRemove() throws {
        let link = try FolderLinks.add(other, to: project)
        XCTAssertEqual(link.lastPathComponent, "docs")
        XCTAssertEqual(FolderLinks.list(in: project.path), [.init(name: "docs", target: other.path)])
        // Same folder again: no second link.
        XCTAssertEqual(try FolderLinks.add(other, to: project).lastPathComponent, "docs")

        let entry = try XCTUnwrap(FileTree.children(of: project).first { $0.name == "docs" })
        XCTAssertTrue(entry.isDirectory)
        XCTAssertEqual(entry.linkTarget, other.path)
        let sub = try XCTUnwrap(FileTree.children(of: entry.url).first)
        XCTAssertEqual(sub.url.path, project.path + "/docs/sub")
        XCTAssertNil(sub.linkTarget)
        // Deeper down too, the path stays the one through the link.
        XCTAssertEqual(FileTree.children(of: sub.url).map(\.url.path), [project.path + "/docs/sub/a.md"])

        try FolderLinks.remove(link)
        XCTAssertEqual(FolderLinks.list(in: project.path), [])
        XCTAssertTrue(fm.fileExists(atPath: other.path + "/sub/a.md"))
        XCTAssertThrowsError(try FolderLinks.remove(project.appendingPathComponent("src")))
    }

    func testTakenNameAndRefusals() throws {
        try fm.createDirectory(at: project.appendingPathComponent("Docs"), withIntermediateDirectories: true)
        XCTAssertEqual(try FolderLinks.add(other, to: project).lastPathComponent, "docs-2")
        XCTAssertThrowsError(try FolderLinks.add(project, to: project))
        XCTAssertThrowsError(try FolderLinks.add(base, to: project))
        XCTAssertThrowsError(try FolderLinks.add(project.appendingPathComponent("src"), to: project))
    }

    func testLocate() throws {
        try FolderLinks.add(other, to: project)
        let inside = try XCTUnwrap(FolderLinks.locate(project.path + "/src/x.txt", root: project.path))
        XCTAssertEqual(inside.root, project.path)
        XCTAssertEqual(inside.relative, "src/x.txt")
        let linked = try XCTUnwrap(FolderLinks.locate(project.path + "/docs/sub/a.md", root: project.path))
        XCTAssertEqual(linked.root, project.path)
        XCTAssertEqual(linked.relative, "docs/sub/a.md")
        let ws = CodeBridge(root: project.path).workspace
        let doc = try ws.open(linked.relative)
        XCTAssertEqual(doc.content, "hi")
        guard case .saved = try ws.save(linked.relative, content: "v2", baseHash: doc.hash) else { return XCTFail() }
        XCTAssertEqual(try String(contentsOf: other.appendingPathComponent("sub/a.md"), encoding: .utf8), "v2")
        // Links are followed only when asked for.
        XCTAssertThrowsError(try CodeWorkspace(root: project.path).open(linked.relative))
        // A link deeper down opens from the folder it leads to.
        let far = base.appendingPathComponent("far")
        try fm.createDirectory(at: far, withIntermediateDirectories: true)
        try "f".write(to: far.appendingPathComponent("f.txt"), atomically: true, encoding: .utf8)
        try fm.createSymbolicLink(atPath: project.path + "/src/deep", withDestinationPath: far.path)
        let deep = try XCTUnwrap(FolderLinks.locate(project.path + "/src/deep/f.txt", root: project.path))
        XCTAssertEqual(deep.root, far.path)
        XCTAssertEqual(deep.relative, "f.txt")
        // The real path of the same file opens in the same place.
        let real = try XCTUnwrap(FolderLinks.locate(other.path + "/sub/a.md", root: project.path))
        XCTAssertEqual(real.root, project.path)
        XCTAssertEqual(real.relative, "docs/sub/a.md")
        XCTAssertNil(FolderLinks.locate(base.path + "/elsewhere/b.md", root: project.path))
    }

    func testEditsInLinkedFolderNeedNoCard() throws {
        let edit: JSONValue = ["file_path": .string(other.path + "/sub/a.md")]
        XCTAssertFalse(AutoApprove.allows(toolName: "Edit", input: edit, folder: project.path))
        try FolderLinks.add(other, to: project)
        XCTAssertTrue(AutoApprove.allows(toolName: "Edit", input: edit, folder: project.path))
        XCTAssertFalse(AutoApprove.allows(toolName: "Edit", input: ["file_path": .string(base.path + "/elsewhere/b.md")],
                                          folder: project.path))
    }

    func testLinkStaysOutOfGit() throws {
        XCTAssertTrue(Git.run(["init", "-q"], cwd: base.path).ok)
        let spaced = base.appendingPathComponent("elsewhere/my [docs]")
        try fm.createDirectory(at: spaced, withIntermediateDirectories: true)
        try FolderLinks.add(spaced, to: project)
        let status = Git.run(["status", "--porcelain", "-uall", "--", "project"], cwd: base.path)
        XCTAssertTrue(status.ok)
        XCTAssertEqual(status.out, "?? project/src/x.txt")
    }
}
