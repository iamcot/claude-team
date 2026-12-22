import Foundation

/// One entry of the project file explorer.
public struct FileEntry: Equatable, Hashable, Sendable, Identifiable {
    public let url: URL
    public let isDirectory: Bool
    /// Real path a symlink points to; nil for a normal file or folder.
    public var linkTarget: String? = nil
    public var id: String { url.path }
    public var name: String { url.lastPathComponent }
}

public enum FileTree {
    /// Folders not shown in the explorer (heavy or internal).
    public static let hiddenNames: Set<String> = [
        ".git", ".build", ".claude-team", "node_modules", ".DS_Store", ".swiftpm", "DerivedData", ".idea", ".gradle",
    ]

    /// Children of a folder: folders first, then files, case-insensitive by name. Hidden dot-files are kept
    /// (`.github`, `.env.example`…) except the ones in `hiddenNames`.
    public static func children(of dir: URL, fileManager: FileManager = .default) -> [FileEntry] {
        let keys: [URLResourceKey] = [.isDirectoryKey]
        // A linked folder is read at its real place, but its children keep the path through the link.
        let linked = FolderLinks.destination(of: dir, fileManager: fileManager)
        let source = linked.map { URL(fileURLWithPath: $0, isDirectory: true) } ?? dir
        guard let urls = try? fileManager.contentsOfDirectory(at: source, includingPropertiesForKeys: keys, options: []) else {
            return []
        }
        return urls.compactMap { u -> FileEntry? in
            guard !hiddenNames.contains(u.lastPathComponent) else { return nil }
            let isDir = (try? u.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            let target = FolderLinks.destination(of: u, fileManager: fileManager)
            let folder = target.map { FolderLinks.isFolder($0, fileManager) } ?? isDir
            // Built from `dir`, not `u`: anywhere below a link macOS returns the real path, which is outside the project.
            let url = dir.appendingPathComponent(u.lastPathComponent, isDirectory: folder)
            return FileEntry(url: url, isDirectory: folder, linkTarget: target)
        }
        .sorted { a, b in
            if a.isDirectory != b.isDirectory { return a.isDirectory }
            return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
        }
    }

    public enum Content: Equatable, Sendable {
        case text(String)
        case binary
        case tooLarge(bytes: Int)
        case unreadable(String)
    }

    /// Reads a file for the viewer: text up to `limit` bytes, otherwise a reason.
    public static func read(_ url: URL, limit: Int = 2_000_000) -> Content {
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        if size > limit { return .tooLarge(bytes: size) }
        do {
            let data = try Data(contentsOf: url)
            if data.prefix(8000).contains(0) { return .binary }
            return .text(String(decoding: data, as: UTF8.self))
        } catch {
            return .unreadable(error.localizedDescription)
        }
    }
}

/// Create / rename / delete in the file explorer. Names are single path components; nothing is overwritten.
public enum FileOps {
    public enum Failure: Error, Equatable, CustomStringConvertible {
        case badName(String)
        case exists(String)
        case io(String)
        public var description: String {
            switch self {
            case .badName(let n): return "“\(n)” is not a valid name."
            case .exists(let n): return "“\(n)” already exists here."
            case .io(let m): return m
            }
        }
    }

    /// A valid single file/folder name (trimmed), or a failure.
    public static func validName(_ raw: String) throws -> String {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name != ".", name != "..", !name.contains("/"), !name.contains(":") else {
            throw Failure.badName(raw)
        }
        return name
    }

    /// Creates an empty file named `name` in `dir`.
    @discardableResult
    public static func createFile(named name: String, in dir: URL, fileManager: FileManager = .default) throws -> URL {
        let url = dir.appendingPathComponent(try validName(name))
        guard !fileManager.fileExists(atPath: url.path) else { throw Failure.exists(url.lastPathComponent) }
        guard fileManager.createFile(atPath: url.path, contents: Data()) else { throw Failure.io("Could not create \(url.path)") }
        return url
    }

    @discardableResult
    public static func createFolder(named name: String, in dir: URL, fileManager: FileManager = .default) throws -> URL {
        let url = dir.appendingPathComponent(try validName(name), isDirectory: true)
        guard !fileManager.fileExists(atPath: url.path) else { throw Failure.exists(url.lastPathComponent) }
        do { try fileManager.createDirectory(at: url, withIntermediateDirectories: false) } catch {
            throw Failure.io(error.localizedDescription)
        }
        return url
    }

    @discardableResult
    public static func rename(_ url: URL, to name: String, fileManager: FileManager = .default) throws -> URL {
        let dest = url.deletingLastPathComponent().appendingPathComponent(try validName(name))
        if dest.path == url.path { return url }
        // Case-only rename on a case-insensitive disk: the destination "exists" but is the same file.
        let caseOnly = dest.path.lowercased() == url.path.lowercased()
        guard caseOnly || !fileManager.fileExists(atPath: dest.path) else { throw Failure.exists(dest.lastPathComponent) }
        do { try fileManager.moveItem(at: url, to: dest) } catch { throw Failure.io(error.localizedDescription) }
        return dest
    }

    /// Moves to the Trash (recoverable), not a permanent delete.
    public static func trash(_ url: URL, fileManager: FileManager = .default) throws {
        do { try fileManager.trashItem(at: url, resultingItemURL: nil) } catch { throw Failure.io(error.localizedDescription) }
    }
}
