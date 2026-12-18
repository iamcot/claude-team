import Foundation
import CryptoKit

/// Files of a code panel (project folder or a thread's worktree), for the Monaco editor:
/// list, open, save with a conflict check, and the changes against a git base. Every path is relative to `root`
/// and must stay inside it (no `..`, no symlink leading out).
public struct CodeWorkspace: Sendable {
    public let root: URL

    public init(root: String) {
        self.root = URL(fileURLWithPath: root, isDirectory: true).standardizedFileURL
    }

    public enum Failure: Error, Equatable, CustomStringConvertible {
        case outside(String)
        case notText(String)
        case io(String)
        public var description: String {
            switch self {
            case .outside(let p): return "Path is outside the folder: \(p)"
            case .notText(let p): return "Not a text file (binary or too large): \(p)"
            case .io(let m): return m
            }
        }
    }

    public static let maxBytes = 5_000_000

    /// Absolute URL of `relative`, refusing anything that resolves outside `root` (also through symlinks).
    public func resolve(_ relative: String) throws -> URL {
        let trimmed = relative.hasPrefix("/") ? String(relative.drop(while: { $0 == "/" })) : relative
        if trimmed.split(separator: "/").contains("..") { throw Failure.outside(relative) }
        let url = trimmed.isEmpty ? root : root.appendingPathComponent(trimmed).standardizedFileURL
        let realRoot = root.resolvingSymlinksInPath().path
        // For a file that does not exist yet, check its parent folder.
        var probe = url
        while !FileManager.default.fileExists(atPath: probe.path), probe.path.count > root.path.count {
            probe = probe.deletingLastPathComponent()
        }
        let real = probe.resolvingSymlinksInPath().path
        guard real == realRoot || real.hasPrefix(realRoot + "/") else { throw Failure.outside(relative) }
        return url
    }

    public struct Entry: Equatable, Sendable, Codable {
        public let name: String
        public let path: String
        public let dir: Bool
    }

    /// Children of a folder (same hidden names and order as the sidebar explorer).
    public func list(_ relative: String) throws -> [Entry] {
        let dir = try resolve(relative)
        let base = relative.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return FileTree.children(of: dir).map { e in
            Entry(name: e.name, path: base.isEmpty ? e.name : base + "/" + e.name, dir: e.isDirectory)
        }
    }

    public struct Document: Equatable, Sendable {
        public let content: String
        public let hash: String
    }

    public static func hash(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    public func open(_ relative: String) throws -> Document {
        let url = try resolve(relative)
        let data: Data
        do { data = try Data(contentsOf: url) } catch { throw Failure.io(error.localizedDescription) }
        guard data.count <= Self.maxBytes, !data.prefix(8000).contains(0) else { throw Failure.notText(relative) }
        return Document(content: String(decoding: data, as: UTF8.self), hash: Self.hash(data))
    }

    /// Hash of the file on disk now (nil if it does not exist).
    public func currentHash(_ relative: String) throws -> String? {
        let url = try resolve(relative)
        guard let data = try? Data(contentsOf: url) else { return nil }
        return Self.hash(data)
    }

    public enum SaveResult: Equatable, Sendable {
        case saved(hash: String)
        /// The file changed on disk since it was opened (`baseHash`); nothing written.
        case conflict(currentHash: String?)
    }

    /// Writes `content` if the file on disk still has `baseHash` (nil = new file that must not exist), or `force`.
    public func save(_ relative: String, content: String, baseHash: String?, force: Bool = false) throws -> SaveResult {
        let url = try resolve(relative)
        let current = try currentHash(relative)
        if !force && current != baseHash { return .conflict(currentHash: current) }
        let data = Data(content.utf8)
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
        } catch {
            throw Failure.io(error.localizedDescription)
        }
        return .saved(hash: Self.hash(data))
    }

    // MARK: - Diff against git

    public struct Change: Equatable, Sendable, Codable {
        /// A, M, D, R (renamed: `path` is the new path), ? (untracked).
        public let status: String
        public let path: String
        /// Lines added and removed since the base (nil for binary files or when git did not say).
        public var added: Int? = nil
        public var removed: Int? = nil
    }

    /// Commit the worktree is compared with: where its HEAD forked from `against` (the project's HEAD),
    /// or HEAD itself when there is no `against`.
    public func diffBase(against: String?) -> String? {
        let cwd = root.path
        guard Git.topLevel(cwd) != nil else { return nil }
        if let against, !against.isEmpty {
            let target = Git.run(["-C", against, "rev-parse", "HEAD"], cwd: cwd)
            if target.ok, !target.out.isEmpty {
                let mb = Git.run(["merge-base", "HEAD", target.out], cwd: cwd)
                if mb.ok, !mb.out.isEmpty { return mb.out }
            }
        }
        let head = Git.run(["rev-parse", "HEAD"], cwd: cwd)
        return head.ok && !head.out.isEmpty ? head.out : nil
    }

    /// Files changed since `base` (committed and not), plus untracked files.
    public func changes(base: String) -> [Change] {
        let cwd = root.path
        let r = Git.run(["diff", "--relative", "--name-status", "-M", base, "--"], cwd: cwd)
        var out = Self.parseNameStatus(r.ok ? r.out : "")
        let n = Git.runRaw(["diff", "--relative", "--numstat", "-z", "-M", base, "--"], cwd: cwd)
        if n.ok {
            let counts = Self.parseNumstat(n.out)
            for i in out.indices {
                if let c = counts[out[i].path] { out[i].added = c.added; out[i].removed = c.removed }
            }
        }
        let u = Git.run(["ls-files", "--others", "--exclude-standard"], cwd: cwd)
        if u.ok {
            for line in u.out.split(separator: "\n") where !line.isEmpty {
                let path = String(line)
                out.append(Change(status: "?", path: path, added: lineCount(path), removed: 0))
            }
        }
        return out
    }

    /// Parses `git diff --numstat -z`: `12\t3\tpath\0`, or `12\t3\t\0old\0new\0` for a rename;
    /// binary files show `-\t-` (nil counts). Keyed by the (new) path.
    public static func parseNumstat(_ text: String) -> [String: (added: Int?, removed: Int?)] {
        var out: [String: (added: Int?, removed: Int?)] = [:]
        var tokens = text.split(separator: "\0", omittingEmptySubsequences: false).map(String.init)[...]
        while let head = tokens.popFirst() {
            let parts = head.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
            guard parts.count == 3 else { continue }
            var path = parts[2]
            if path.isEmpty {  // rename: old and new paths follow as their own tokens
                _ = tokens.popFirst()
                guard let new = tokens.popFirst() else { break }
                path = new
            }
            out[path] = (Int(parts[0]), Int(parts[1]))
        }
        return out
    }

    /// Lines in a new (untracked) text file, for its +N; nil for big or binary files.
    func lineCount(_ relative: String) -> Int? {
        guard let url = try? resolve(relative),
              let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize, size <= 2_000_000,
              let data = try? Data(contentsOf: url), !data.contains(0) else { return nil }
        if data.isEmpty { return 0 }
        let newlines = data.reduce(0) { $0 + ($1 == 10 ? 1 : 0) }
        return data.last == 10 ? newlines : newlines + 1
    }

    /// Parses `git diff --name-status` output (`M\tpath`, `R100\told\tnew`).
    public static func parseNameStatus(_ text: String) -> [Change] {
        text.split(separator: "\n").compactMap { line in
            let parts = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard parts.count >= 2, let code = parts[0].first else { return nil }
            return Change(status: String(code), path: parts[parts.count - 1])
        }
    }

    /// Content of `relative` at `base` ("" if it did not exist there).
    public func baseContent(_ relative: String, base: String) -> String {
        let r = Git.runRaw(["show", "\(base):./\(relative)"], cwd: root.path)
        return r.ok ? r.out : ""
    }

    /// Modification date of a file (for the change watcher).
    public func modified(_ relative: String) -> Date? {
        guard let url = try? resolve(relative) else { return nil }
        return try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
    }
}
