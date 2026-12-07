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
