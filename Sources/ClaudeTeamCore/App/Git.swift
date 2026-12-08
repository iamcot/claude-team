import Foundation

/// Small synchronous git helpers (worktrees for code threads).
public enum Git {
    public struct Output: Sendable {
        public var status: Int32
        public var out: String
        public var err: String
        public var ok: Bool { status == 0 }
    }

    public static func run(_ args: [String], cwd: String) -> Output {
        var o = runRaw(args, cwd: cwd)
        o.out = o.out.trimmingCharacters(in: .whitespacesAndNewlines)
        o.err = o.err.trimmingCharacters(in: .whitespacesAndNewlines)
        return o
    }

    /// Like `run` but stdout is kept as is (file contents from `git show`).
    public static func runRaw(_ args: [String], cwd: String) -> Output {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        p.arguments = ["git"] + args
        p.currentDirectoryURL = URL(fileURLWithPath: cwd)
        var env = ProcessInfo.processInfo.environment
        env["GIT_TERMINAL_PROMPT"] = "0"
        p.environment = env
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        do { try p.run() } catch { return Output(status: -1, out: "", err: error.localizedDescription) }
        let o = out.fileHandleForReading.readDataToEndOfFile()
        let e = err.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return Output(status: p.terminationStatus,
                      out: String(decoding: o, as: UTF8.self),
                      err: String(decoding: e, as: UTF8.self))
    }

    /// Root of the repository containing `dir`, or nil if it is not a git repository.
    public static func topLevel(_ dir: String) -> String? {
        let r = run(["rev-parse", "--show-toplevel"], cwd: dir)
        return r.ok && !r.out.isEmpty ? r.out : nil
    }

    /// Adds `pattern` to the repository's `.git/info/exclude` (not committed, unlike .gitignore).
    public static func ensureExcluded(repo: String, pattern: String) {
        let r = run(["rev-parse", "--git-path", "info/exclude"], cwd: repo)
        guard r.ok, !r.out.isEmpty else { return }
        let path = r.out.hasPrefix("/") ? r.out : (repo as NSString).appendingPathComponent(r.out)
        let existing = (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
        guard !existing.split(separator: "\n").contains(where: { $0.trimmingCharacters(in: .whitespaces) == pattern }) else { return }
        try? FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent,
                                                 withIntermediateDirectories: true)
        let line = (existing.isEmpty || existing.hasSuffix("\n") ? "" : "\n") + pattern + "\n"
        if let h = FileHandle(forWritingAtPath: path) {
            h.seekToEndOfFile(); h.write(Data(line.utf8)); try? h.close()
        } else {
            try? line.write(toFile: path, atomically: true, encoding: .utf8)
        }
    }

    /// `git worktree add <path> -b <branch> <base>`.
    public static func addWorktree(repo: String, path: String, branch: String, base: String) -> Output {
        run(["worktree", "add", path, "-b", branch, base], cwd: repo)
    }

    /// Lowercase ASCII slug for branch and folder names.
    public static func slug(_ title: String, maxLength: Int = 32) -> String {
        let folded = title.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .replacingOccurrences(of: "đ", with: "d").replacingOccurrences(of: "Đ", with: "d")
        var out = ""
        var lastDash = true
        for ch in folded.lowercased() {
            if ch.isASCII && (ch.isLetter || ch.isNumber) {
                out.append(ch); lastDash = false
            } else if !lastDash {
                out.append("-"); lastDash = true
            }
            if out.count >= maxLength { break }
        }
        while out.hasSuffix("-") { out.removeLast() }
        return out.isEmpty ? "thread" : out
    }
}

/// Commit, push and removal of a thread's worktree (thread header buttons).
public enum WorktreeOps {
    /// `git status --porcelain` lines: uncommitted changes, untracked files included.
    public static func uncommitted(_ worktree: String) -> [String] {
        let r = Git.run(["status", "--porcelain"], cwd: worktree)
        guard r.ok else { return [] }
        return r.out.split(separator: "\n").map(String.init)
    }

    /// Commits ahead of the upstream, or of `base` when the branch was never pushed.
    public static func unpushedCount(_ worktree: String, base: String? = nil) -> Int? {
        let up = Git.run(["rev-list", "--count", "@{upstream}..HEAD"], cwd: worktree)
        if up.ok { return Int(up.out) }
        guard let base else { return nil }
        let r = Git.run(["rev-list", "--count", "\(base)..HEAD"], cwd: worktree)
        return r.ok ? Int(r.out) : nil
    }

    /// Default branch of the main checkout the worktree forked from (`HEAD` of `repo`).
    public static func baseBranch(repo: String) -> String? {
        let r = Git.run(["rev-parse", "--abbrev-ref", "HEAD"], cwd: repo)
        return r.ok && !r.out.isEmpty && r.out != "HEAD" ? r.out : nil
    }

    public enum Failure: Error, CustomStringConvertible {
        case git(String)
        public var description: String { if case .git(let s) = self { return s }; return "" }
    }

    /// `git add -A` + `git commit -m`. Nothing to commit is not an error (returns false).
    @discardableResult
    public static func commitAll(_ worktree: String, message: String) throws -> Bool {
        let msg = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !msg.isEmpty else { throw Failure.git("The commit message is empty.") }
        guard !uncommitted(worktree).isEmpty else { return false }
        let add = Git.run(["add", "-A"], cwd: worktree)
        guard add.ok else { throw Failure.git("git add failed: \(add.err)") }
        let c = Git.run(["commit", "-m", msg], cwd: worktree)
        guard c.ok else { throw Failure.git("git commit failed: \(c.err.isEmpty ? c.out : c.err)") }
        return true
    }

    /// `git push -u <remote> <branch>`. No terminal prompt: credentials must come from a helper or SSH agent.
    public static func push(_ worktree: String, branch: String) throws {
        let remotes = Git.run(["remote"], cwd: worktree)
        let names = remotes.out.split(separator: "\n").map(String.init)
        guard let remote = names.contains("origin") ? "origin" : names.first else {
            throw Failure.git("This repository has no remote to push to.")
        }
        let r = Git.run(["push", "-u", remote, branch], cwd: worktree)
        guard r.ok else { throw Failure.git("git push failed: \(r.err)") }
    }

    /// Bases a thread can merge back into: anything but the protected main lines (those go through a PR).
    public static func canMergeBack(into base: String?) -> Bool {
        guard let b = base, !b.isEmpty, b != "HEAD" else { return false }
        return !["main", "master", "trunk", "develop"].contains(b)
    }

    /// Folder where `branch` is checked out (main checkout or another worktree), from `git worktree list`.
    public static func checkout(of branch: String, repo: String) -> String? {
        let r = Git.run(["worktree", "list", "--porcelain"], cwd: repo)
        guard r.ok else { return nil }
        var path: String?
        for line in r.out.split(separator: "\n", omittingEmptySubsequences: false).map(String.init) {
            if line.hasPrefix("worktree ") { path = String(line.dropFirst("worktree ".count)) }
            if line == "branch refs/heads/\(branch)" { return path }
            if line.isEmpty { path = nil }
        }
        return nil
    }

    public enum MergeResult: Equatable {
        case merged
        /// Conflicting files; the merge was aborted, nothing changed.
        case conflict([String])
    }

    /// Merges `branch` into `base` with a merge commit (`--no-ff`). Runs where `base` is checked out (it must have
    /// no uncommitted changes to tracked files), else in a temporary worktree that is removed afterwards. On a
    /// conflict the merge is aborted.
    public static func merge(_ branch: String, into base: String, repo: String, message: String) throws -> MergeResult {
        var target = checkout(of: base, repo: repo)
        var temp: String?
        if let t = target {
            let dirty = Git.run(["status", "--porcelain", "--untracked-files=no"], cwd: t)
            if dirty.ok && !dirty.out.isEmpty {
                throw Failure.git("\(base) is checked out in \(t) and has uncommitted changes. Commit or stash them first.")
            }
        } else {
            let path = (repo as NSString).appendingPathComponent(".claude-team/merge-\(Git.slug(base))-\(UUID().uuidString.prefix(6))")
            Git.ensureExcluded(repo: repo, pattern: ".claude-team/")
            let add = Git.run(["worktree", "add", path, base], cwd: repo)
            guard add.ok else { throw Failure.git("Could not check out \(base): \(add.err)") }
            target = path
            temp = path
        }
        defer { if let temp { _ = Git.run(["worktree", "remove", "--force", temp], cwd: repo) } }
        let dir = target!
        let m = Git.run(["merge", "--no-ff", "-m", message, branch], cwd: dir)
        if m.ok { return .merged }
        let u = Git.run(["diff", "--name-only", "--diff-filter=U"], cwd: dir)
        let files = u.out.split(separator: "\n").map(String.init)
        _ = Git.run(["merge", "--abort"], cwd: dir)
        if !files.isEmpty { return .conflict(files) }
        throw Failure.git("git merge failed: \(m.err.isEmpty ? m.out : m.err)")
    }

    /// `git branch -d` (only when merged).
    public static func deleteBranch(_ branch: String, repo: String) throws {
        let r = Git.run(["branch", "-d", branch], cwd: repo)
        guard r.ok else { throw Failure.git("git branch -d failed: \(r.err)") }
    }

    /// `git worktree remove`; `force` also drops uncommitted changes. The branch is kept.
    public static func remove(repo: String, worktree: String, force: Bool) throws {
        var args = ["worktree", "remove"]
        if force { args.append("--force") }
        args.append(worktree)
        let r = Git.run(args, cwd: repo)
        if r.ok { return }
        // Already gone from disk: just prune the stale entry.
        if !FileManager.default.fileExists(atPath: worktree) {
            _ = Git.run(["worktree", "prune"], cwd: repo)
            return
        }
        throw Failure.git("git worktree remove failed: \(r.err)")
    }
}
