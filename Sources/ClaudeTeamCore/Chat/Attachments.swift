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

extension Attachments {
    private static let pathPattern = try! NSRegularExpression(
        pattern: #"(?:~|/)[^\s`'"()<>\[\]{}|,;]+"#, options: [])

    /// Absolute (or ~) file paths written in a message, in order, without duplicates. Trailing punctuation is dropped.
    public static func paths(in text: String) -> [String] {
        var out: [String] = []
        let ns = text as NSString
        for m in pathPattern.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            // Only at the start of a word (not the "/b" in "a/b" or in a URL).
            if m.range.location > 0 {
                let prev = ns.substring(with: NSRange(location: m.range.location - 1, length: 1))
                if prev.rangeOfCharacter(from: .whitespacesAndNewlines) == nil && !"`'\"(<[*_".contains(prev) { continue }
            }
            var p = ns.substring(with: m.range)
            while let last = p.last, ".:!?".contains(last) { p.removeLast() }
            if p.hasPrefix("~") { p = (p as NSString).expandingTildeInPath }
            guard p.count > 1, (p as NSString).pathComponents.count > 2 || p.hasPrefix(NSHomeDirectory()) else { continue }
            if !out.contains(p) { out.append(p) }
        }
        return out
    }

    /// Files an assistant turn hands to the user: images it names, reads or writes, and other files it names or
    /// writes. Existing regular files only (`exists`), at most `limit`.
    public static func shared(text: String, toolCalls: [ToolCallItem], limit: Int = 8,
                              exists: (String) -> Bool) -> [String] {
        var out = images(text: text, toolCalls: toolCalls)
        for p in paths(in: text) where !out.contains(p) { out.append(p) }
        for c in toolCalls where ["Write", "Edit", "MultiEdit"].contains(c.name) && c.summary.hasPrefix("/") {
            if !out.contains(c.summary) { out.append(c.summary) }
        }
        return Array(out.filter(exists).prefix(limit))
    }

    /// Images an assistant turn points at: paths in its text and files it read or wrote.
    public static func images(text: String, toolCalls: [ToolCallItem]) -> [String] {
        var out = paths(in: text).filter(isImage)
        for c in toolCalls where ["Read", "Write", "Edit"].contains(c.name) && isImage(c.summary) {
            let p = (c.summary as NSString).expandingTildeInPath
            if !out.contains(p) { out.append(p) }
        }
        return out
    }
}
