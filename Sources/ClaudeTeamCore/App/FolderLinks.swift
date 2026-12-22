import Foundation

/// Folders from elsewhere on the machine shown inside the project: real symlinks at the project's top level, so
/// claude, the terminal and other editors see them too. The app keeps no list of its own.
public enum FolderLinks {
    public struct Link: Equatable, Sendable {
        public let name: String
        /// Real folder the link points to.
        public let target: String
    }

    public enum Failure: Error, Equatable, CustomStringConvertible {
        case notFolder(String)
        case containsProject(String)
        case alreadyInside(String)
        case notLink(String)
        case io(String)
        public var description: String {
            switch self {
            case .notFolder(let n): return "“\(n)” is not a folder."
            case .containsProject(let n): return "“\(n)” is the project folder or contains it, so it cannot be linked here."
            case .alreadyInside(let n): return "“\(n)” is already inside the project folder."
            case .notLink(let n): return "“\(n)” is not a link."
            case .io(let m): return m
            }
        }
    }

    /// Where the symlink at `url` points (all links followed); nil when it is not a symlink.
    public static func destination(of url: URL, fileManager: FileManager = .default) -> String? {
        guard let raw = try? fileManager.destinationOfSymbolicLink(atPath: url.path) else { return nil }
        let abs = raw.hasPrefix("/") ? raw : (url.deletingLastPathComponent().path as NSString).appendingPathComponent(raw)
        return URL(fileURLWithPath: abs).resolvingSymlinksInPath().path
    }

    static func isFolder(_ path: String, _ fm: FileManager = .default) -> Bool {
        var dir: ObjCBool = false
        return fm.fileExists(atPath: path, isDirectory: &dir) && dir.boolValue
    }

    private static func isInside(_ path: String, _ root: String) -> Bool {
        path == root || path.hasPrefix(root.hasSuffix("/") ? root : root + "/")
    }

    /// Links to outside folders at the top level of `root`, by name.
    public static func list(in root: String, fileManager: FileManager = .default) -> [Link] {
        let real = URL(fileURLWithPath: root).resolvingSymlinksInPath().path
        let names = (try? fileManager.contentsOfDirectory(atPath: root)) ?? []
        return names.sorted().compactMap { name in
            guard !FileTree.hiddenNames.contains(name),
                  let target = destination(of: URL(fileURLWithPath: root).appendingPathComponent(name), fileManager: fileManager),
                  isFolder(target, fileManager), !isInside(target, real) else { return nil }
            return Link(name: name, target: target)
        }
    }

    /// Links `folder` at the top level of `root` under its own name ("name-2" when that is taken) and keeps the link
    /// out of git. Linking the same folder again returns the link that is already there.
    @discardableResult
    public static func add(_ folder: URL, to root: URL, fileManager: FileManager = .default) throws -> URL {
        let target = folder.resolvingSymlinksInPath().path
        let base = folder.lastPathComponent
        guard isFolder(target, fileManager) else { throw Failure.notFolder(base) }
        let real = root.resolvingSymlinksInPath().path
        if isInside(real, target) { throw Failure.containsProject(base) }
        if isInside(target, real) { throw Failure.alreadyInside(base) }
        if let old = list(in: root.path, fileManager: fileManager).first(where: { $0.target == target }) {
            return root.appendingPathComponent(old.name)
        }
        // Names on disk, not fileExists: a broken link also takes its name. macOS disks usually ignore case.
        let taken = Set(((try? fileManager.contentsOfDirectory(atPath: root.path)) ?? []).map { $0.lowercased() })
        var name = base, n = 2
        while taken.contains(name.lowercased()) { name = "\(base)-\(n)"; n += 1 }
        let link = root.appendingPathComponent(name)
        do { try fileManager.createSymbolicLink(atPath: link.path, withDestinationPath: target) } catch {
            throw Failure.io(error.localizedDescription)
        }
        excludeFromGit(link)
        return link
    }

    /// Removes only the link; the folder it points to is not touched.
    public static func remove(_ link: URL, fileManager: FileManager = .default) throws {
        guard (try? fileManager.destinationOfSymbolicLink(atPath: link.path)) != nil else {
            throw Failure.notLink(link.lastPathComponent)
        }
        do { try fileManager.removeItem(atPath: link.path) } catch { throw Failure.io(error.localizedDescription) }
    }

    /// The link holds a path of this machine only, so it goes in `.git/info/exclude` and never shows in Changes.
    public static func excludeFromGit(_ link: URL) {
        let dir = link.deletingLastPathComponent().path
        let prefix = Git.run(["rev-parse", "--show-prefix"], cwd: dir)
        guard prefix.ok else { return }
        // No trailing slash: git sees a symlink as a file.
        Git.ensureExcluded(repo: dir, pattern: "/" + escapeForGit(prefix.out + link.lastPathComponent))
    }

    /// Escapes the characters that are special in a gitignore pattern.
    static func escapeForGit(_ path: String) -> String {
        path.reduce(into: "") { out, c in
            if "\\*?[ ".contains(c) { out.append("\\") }
            out.append(c)
        }
    }

    /// Folder to open `path` (inside `root`) from: `root` itself, also for files of the folders linked at its top
    /// level. A path through any other link leading out (a link deeper down) is opened from the folder it leads to.
    /// The real path of a file in a folder linked at the top level counts as inside too. nil for any other path.
    public static func locate(_ path: String, root: String) -> (root: String, relative: String)? {
        let base = URL(fileURLWithPath: root).standardizedFileURL.path
        let full = URL(fileURLWithPath: path).standardizedFileURL.path
        guard full != base else { return nil }
        guard isInside(full, base) else {
            let real = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
            guard let link = list(in: root).first(where: { real != $0.target && isInside(real, $0.target) }) else { return nil }
            let rest = String(real.dropFirst(link.target.count).drop(while: { $0 == "/" }))
            return (root, link.name + "/" + rest)
        }
        let direct = String(full.dropFirst(base.count).drop(while: { $0 == "/" }))
        if (try? CodeWorkspace(root: root, allowLinks: true).resolve(direct)) != nil { return (root, direct) }
        let parts = full.dropFirst(base.count).split(separator: "/").map(String.init)
        var current = root, relative: [String] = []
        for part in parts {
            relative.append(part)
            let here = URL(fileURLWithPath: current).appendingPathComponent(relative.joined(separator: "/"))
            guard let target = destination(of: here),
                  !isInside(target, URL(fileURLWithPath: current).resolvingSymlinksInPath().path) else { continue }
            if isFolder(target) {
                current = target
                relative = []
            } else {  // a link to one file: open it from its own folder
                current = (target as NSString).deletingLastPathComponent
                relative = [(target as NSString).lastPathComponent]
            }
        }
        return (current, relative.joined(separator: "/"))
    }
}
