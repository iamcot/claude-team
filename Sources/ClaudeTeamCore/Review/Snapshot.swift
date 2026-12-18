import Foundation

/// A work thread's changes, taken from its folder: what `git diff <base>` shows for tracked files (committed and
/// uncommitted) plus the new untracked files. Used to rebuild them in a separate copy of the project.
public struct ChangeSet: Sendable {
    /// Commit the changes sit on: the merge base with the thread's base branch (worktree), else HEAD.
    public var base: String
    /// `git diff <base> --binary`.
    public var patch: Data
    /// New untracked files, path relative to the repository → contents.
    public var untracked: [String: Data]

    public var isEmpty: Bool { patch.isEmpty && untracked.isEmpty }
}

/// Copies of the project for checks that run tests or edit files (mutation test, tests from the ticket): a detached
/// git worktree under `<repo>/.claude-team/checks/`, so nothing they do touches the thread's own folder.
public enum Snapshot {
    /// Dependency folders linked (not copied) into the copy, so its tests can run without an install.
    static let dependencyFolders: Set<String> = ["node_modules", ".venv", "venv", "vendor"]
    static let maxUntrackedBytes = 20_000_000

    /// The changes in the repository holding `folder`. nil: not a git repository or git failed.
    public static func changes(in folder: String, baseBranch: String?) -> ChangeSet? {
        guard let repo = Git.topLevel(folder) else { return nil }
        var base = "HEAD"
        if let b = baseBranch, !b.isEmpty {
            let mb = Git.run(["merge-base", b, "HEAD"], cwd: repo)
            if mb.ok, !mb.out.isEmpty { base = mb.out }
        }
        let rev = Git.run(["rev-parse", base], cwd: repo)
        guard rev.ok, !rev.out.isEmpty else { return nil }
        let diff = Git.runRaw(["diff", rev.out, "--binary"], cwd: repo)
        guard diff.ok else { return nil }
        var files: [String: Data] = [:]
        var total = 0
        let others = Git.runRaw(["ls-files", "--others", "--exclude-standard", "-z"], cwd: repo)
        for rel in others.out.split(separator: "\0").map(String.init) where !rel.isEmpty {
            guard let data = try? Data(contentsOf: URL(fileURLWithPath: repo).appendingPathComponent(rel)) else { continue }
            total += data.count
            if total > maxUntrackedBytes { break }
            files[rel] = data
        }
        return ChangeSet(base: rev.out, patch: Data(diff.out.utf8), untracked: files)
    }

    /// A detached worktree of `repo` at `base`, with the dependency folders linked. Returns its path.
    public static func make(repo: String, name: String, base: String) -> Result<String, WorktreeOps.Failure> {
        Git.ensureExcluded(repo: repo, pattern: ".claude-team/")
        let path = (repo as NSString).appendingPathComponent(".claude-team/checks/\(name)")
        let r = Git.run(["worktree", "add", "--detach", path, base], cwd: repo)
        guard r.ok else { return .failure(.git("git worktree add failed: \(r.err)")) }
        linkDependencies(from: repo, to: path)
        return .success(path)
    }

    /// Puts the change set into the copy. Returns what did not go in (empty = all applied). A patch that does not
    /// apply cleanly leaves conflict markers (`--3way`); a new file whose path already exists in the copy is skipped.
    public static func apply(_ c: ChangeSet, to copy: String) -> [String] {
        var problems: [String] = []
        if !c.patch.isEmpty {
            let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("claudeteam-\(UUID().uuidString).patch")
            do {
                try c.patch.write(to: tmp)
                defer { try? FileManager.default.removeItem(at: tmp) }
                let r = Git.run(["apply", "--3way", "--whitespace=nowarn", tmp.path], cwd: copy)
                if !r.ok { problems.append("git apply: " + (r.err.isEmpty ? r.out : r.err)) }
            } catch {
                problems.append("could not write the patch: \(error.localizedDescription)")
            }
        }
        for (rel, data) in c.untracked.sorted(by: { $0.key < $1.key }) {
            let url = URL(fileURLWithPath: copy).appendingPathComponent(rel)
            if FileManager.default.fileExists(atPath: url.path) {
                problems.append("\(rel) already exists in the copy; the thread's version was not copied")
                continue
            }
            do {
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: url)
            } catch {
                problems.append("could not write \(rel)")
            }
        }
        return problems
    }

    /// Commits everything in the copy (so the next patch applies on a clean index). Nothing to commit is fine.
    public static func commitAll(_ copy: String, message: String) {
        _ = Git.run(["add", "-A"], cwd: copy)
        _ = Git.run(["-c", "user.name=claude-team", "-c", "user.email=claude-team@localhost",
                     "commit", "-q", "--no-verify", "-m", message], cwd: copy)
    }

    public static func remove(repo: String, path: String) {
        let r = Git.run(["worktree", "remove", "--force", path], cwd: repo)
        if !r.ok { try? FileManager.default.removeItem(atPath: path); _ = Git.run(["worktree", "prune"], cwd: repo) }
    }

    /// Links `node_modules` and similar folders (up to 3 levels deep, not inside one another) from the project into
    /// the copy, where git did not bring them.
    static func linkDependencies(from repo: String, to copy: String) {
        let fm = FileManager.default
        let root = URL(fileURLWithPath: repo).resolvingSymlinksInPath()
        let rootPath = root.path.hasSuffix("/") ? root.path : root.path + "/"
        guard let e = fm.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey],
                                    options: [.skipsPackageDescendants]) else { return }
        for case let url as URL in e {
            guard (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { continue }
            let name = url.lastPathComponent
            // /var and /private/var: compare resolved paths.
            let full = url.resolvingSymlinksInPath().path
            guard full.hasPrefix(rootPath) else { e.skipDescendants(); continue }
            let rel = String(full.dropFirst(rootPath.count))
            let depth = rel.split(separator: "/").count
            if name == ".git" || name == ".claude-team" || name == ".build" { e.skipDescendants(); continue }
            if dependencyFolders.contains(name) {
                e.skipDescendants()
                let target = URL(fileURLWithPath: copy).appendingPathComponent(rel)
                if fm.fileExists(atPath: target.deletingLastPathComponent().path), !fm.fileExists(atPath: target.path) {
                    try? fm.createSymbolicLink(at: target, withDestinationURL: url)
                }
                continue
            }
            if depth >= 3 { e.skipDescendants() }
        }
    }
}
