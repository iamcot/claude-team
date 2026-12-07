import Foundation

/// App log in `~/.claudeteam/logs/app.log`, rotated at 2 MB (one old file kept as `app.log.1`).
/// Only events and errors (session start/stop, status changes, failures): never chat content or tool input.
public final class DiagLog: @unchecked Sendable {
    public static let shared = DiagLog()

    public let directory: URL
    public let maxBytes: Int
    private let lock = NSLock()
    private let formatter: ISO8601DateFormatter

    public init(directory: URL = FileManager.default.homeDirectoryForCurrentUser
                    .appendingPathComponent(".claudeteam/logs", isDirectory: true),
                maxBytes: Int = 2 * 1024 * 1024) {
        self.directory = directory
        self.maxBytes = maxBytes
        formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    }

    public var fileURL: URL { directory.appendingPathComponent("app.log") }
    public var oldFileURL: URL { directory.appendingPathComponent("app.log.1") }

    public func log(_ message: String, at date: Date = Date()) {
        let line = "\(formatter.string(from: date)) \(message.replacingOccurrences(of: "\n", with: " "))\n"
        lock.lock(); defer { lock.unlock() }
        let fm = FileManager.default
        try? fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let size = (try? fm.attributesOfItem(atPath: fileURL.path)[.size] as? Int) ?? 0
        if size + line.utf8.count > maxBytes {
            try? fm.removeItem(at: oldFileURL)
            try? fm.moveItem(at: fileURL, to: oldFileURL)
        }
        if let h = try? FileHandle(forWritingTo: fileURL) {
            h.seekToEndOfFile()
            h.write(Data(line.utf8))
            try? h.close()
        } else {
            fm.createFile(atPath: fileURL.path, contents: Data(line.utf8), attributes: [.posixPermissions: 0o600])
        }
    }
}
