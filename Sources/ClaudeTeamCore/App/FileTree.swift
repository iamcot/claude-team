import Foundation

/// One entry of the project file explorer.
public struct FileEntry: Equatable, Hashable, Sendable, Identifiable {
    public let url: URL
    public let isDirectory: Bool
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
        guard let urls = try? fileManager.contentsOfDirectory(at: dir, includingPropertiesForKeys: keys, options: []) else {
            return []
        }
        return urls.compactMap { u -> FileEntry? in
            guard !hiddenNames.contains(u.lastPathComponent) else { return nil }
            let isDir = (try? u.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            return FileEntry(url: u, isDirectory: isDir)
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
