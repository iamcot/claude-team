import Foundation

/// Files the user attaches to a message. They are copied into `~/.claudeteam/attachments/<id>/` (the original may
/// move) and listed in the message in an `[attachments]` block; Claude opens them with Read (text, images, PDF…).
/// The chat shows the block as thumbnails / file chips, not as text.
public enum Attachments {
    public static let open = "[attachments]"
    public static let close = "[/attachments]"
    static let note = "Files the user attached (absolute paths; open them with the Read tool):"

    /// Message text + block listing `paths`.
    public static func compose(_ text: String, paths: [String]) -> String {
        guard !paths.isEmpty else { return text }
        let block = open + "\n" + note + "\n" + paths.map { "- " + $0 }.joined(separator: "\n") + "\n" + close
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? block : t + "\n\n" + block
    }

    /// Splits a message into its text and attached paths (no block: the text unchanged, no paths).
    public static func split(_ message: String) -> (text: String, paths: [String]) {
        guard let o = message.range(of: open), let c = message.range(of: close, range: o.upperBound..<message.endIndex) else {
            return (message, [])
        }
        let inner = message[o.upperBound..<c.lowerBound]
        let paths = inner.split(separator: "\n").compactMap { line -> String? in
            let l = line.trimmingCharacters(in: .whitespaces)
            guard l.hasPrefix("- ") else { return nil }
            return String(l.dropFirst(2))
        }
        let text = (String(message[..<o.lowerBound]) + String(message[c.upperBound...]))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return (text, paths)
    }

    public static let copyLimit = 200 * 1024 * 1024

    /// Copies the files into a new folder under `store` and returns their new paths (a file over `copyLimit`, or one
    /// that cannot be copied, is referenced where it is).
    public static func stash(_ urls: [URL], store: URL,
                             fileManager: FileManager = .default) -> [String] {
        let dir = store.appendingPathComponent(UUID().uuidString.lowercased().prefix(8).description, isDirectory: true)
        try? fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
        var used = Set<String>()
        return urls.map { url in
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            var isDir: ObjCBool = false
            guard fileManager.fileExists(atPath: url.path, isDirectory: &isDir), !isDir.boolValue, size <= copyLimit else {
                return url.path
            }
            var name = url.lastPathComponent
            var n = 2
            while used.contains(name) {
                name = (url.deletingPathExtension().lastPathComponent + " \(n)") + (url.pathExtension.isEmpty ? "" : "." + url.pathExtension)
                n += 1
            }
            used.insert(name)
            let dest = dir.appendingPathComponent(name)
            do { try fileManager.copyItem(at: url, to: dest); return dest.path } catch { return url.path }
        }
    }

    public static let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "gif", "heic", "webp", "tiff", "tif", "bmp"]

    public static func isImage(_ path: String) -> Bool {
        imageExtensions.contains((path as NSString).pathExtension.lowercased())
    }
}
