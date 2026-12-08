import XCTest
@testable import ClaudeTeamCore

/// Merge back of a thread's branch into the feature branch it came from (real git in a temp folder).
final class WorktreeMergeTests: XCTestCase {
    private var repo: String!

    override func setUpWithError() throws {
        repo = FileManager.default.temporaryDirectory.appendingPathComponent("ct-merge-\(UUID().uuidString.prefix(8))").path
        try FileManager.default.createDirectory(atPath: repo, withIntermediateDirectories: true)
        git("init", "-q", "-b", "main")
        git("config", "user.email", "t@example.com")
        git("config", "user.name", "T")
        try "a\n".write(toFile: repo + "/a.txt", atomically: true, encoding: .utf8)
        git("add", "-A"); git("commit", "-qm", "init")
        git("checkout", "-qb", "feature/x")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(atPath: repo)
    }

    @discardableResult
    private func git(_ args: String..., cwd: String? = nil) -> Git.Output {
        let r = Git.run(args, cwd: cwd ?? repo)
        XCTAssertTrue(r.ok, "git \(args): \(r.err)")
        return r
    }

    private func threadWorktree(_ name: String) -> String {
        let path = repo + "/.claude-team/worktrees/\(name)"
        XCTAssertTrue(Git.addWorktree(repo: repo, path: path, branch: "claude-team/\(name)", base: "feature/x").ok)
        return path
    }

    func testCanMergeBack() {
        XCTAssertTrue(WorktreeOps.canMergeBack(into: "feature/x"))
        XCTAssertFalse(WorktreeOps.canMergeBack(into: "main"))
        XCTAssertFalse(WorktreeOps.canMergeBack(into: "master"))
        XCTAssertFalse(WorktreeOps.canMergeBack(into: nil))
    }

    func testMergeIntoCheckedOutFeatureBranch() throws {
        XCTAssertEqual(WorktreeOps.baseBranch(repo: repo), "feature/x")
        let w = threadWorktree("t1")
        try "b\n".write(toFile: w + "/b.txt", atomically: true, encoding: .utf8)
        try WorktreeOps.commitAll(w, message: "add b")
        XCTAssertEqual(WorktreeOps.checkout(of: "feature/x", repo: repo).map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path },
                       URL(fileURLWithPath: repo).resolvingSymlinksInPath().path)
        let r = try WorktreeOps.merge("claude-team/t1", into: "feature/x", repo: repo, message: "Merge t1")
        XCTAssertEqual(r, .merged)
        XCTAssertTrue(FileManager.default.fileExists(atPath: repo + "/b.txt"))
        try WorktreeOps.remove(repo: repo, worktree: w, force: false)
        try WorktreeOps.deleteBranch("claude-team/t1", repo: repo)
    }

    func testMergeIntoBranchNotCheckedOutUsesTempWorktree() throws {
        let w = threadWorktree("t2")
        git("checkout", "-q", "main")
        try "c\n".write(toFile: w + "/c.txt", atomically: true, encoding: .utf8)
        try WorktreeOps.commitAll(w, message: "add c")
        XCTAssertEqual(try WorktreeOps.merge("claude-team/t2", into: "feature/x", repo: repo, message: "Merge t2"), .merged)
        let files = git("ls-tree", "--name-only", "feature/x").out
        XCTAssertTrue(files.contains("c.txt"))
        let list = git("worktree", "list").out
        XCTAssertFalse(list.contains(".claude-team/merge-"), list)
    }

    func testConflictAbortsMerge() throws {
        let w = threadWorktree("t3")
        try "thread\n".write(toFile: w + "/a.txt", atomically: true, encoding: .utf8)
        try WorktreeOps.commitAll(w, message: "thread edit")
        try "feature\n".write(toFile: repo + "/a.txt", atomically: true, encoding: .utf8)
        git("commit", "-qam", "feature edit")
        let r = try WorktreeOps.merge("claude-team/t3", into: "feature/x", repo: repo, message: "Merge t3")
        XCTAssertEqual(r, .conflict(["a.txt"]))
        XCTAssertEqual(try String(contentsOfFile: repo + "/a.txt", encoding: .utf8), "feature\n")
        XCTAssertTrue(Git.run(["status", "--porcelain", "--untracked-files=no"], cwd: repo).out.isEmpty)
    }
}
