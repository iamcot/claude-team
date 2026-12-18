import Foundation

/// Per-project files kept by the app (outside the project folder):
/// `~/.claudeteam/projects/<id>/memory/*.md` (long-term notes, tools memory_read / memory_write),
/// `instructions.md` (the user's standing instructions, added to the orchestrator's role) and
/// `daily/YYYY-MM-DD.md` (summaries written at each orchestrator handoff).
public struct ProjectMemory: Sendable {
    public let base: URL

    public init(projectId: String, home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        base = home.appendingPathComponent(".claudeteam/projects/\(projectId)", isDirectory: true)
    }

    public var memoryDir: URL { base.appendingPathComponent("memory", isDirectory: true) }
    public var instructionsURL: URL { base.appendingPathComponent("instructions.md") }
    public var dailyDir: URL { base.appendingPathComponent("daily", isDirectory: true) }

    private func ensure(_ dir: URL) throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }

    // MARK: - Memory notes

    /// Note files, relative paths, sorted.
    public func list() -> [String] {
        guard let e = FileManager.default.enumerator(at: memoryDir, includingPropertiesForKeys: [.isRegularFileKey]) else { return [] }
        let root = memoryDir.standardizedFileURL.path + "/"
        var out: [String] = []
        for case let url as URL in e where (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
            let p = url.standardizedFileURL.path
            if p.hasPrefix(root) { out.append(String(p.dropFirst(root.count))) }
        }
        return out.sorted()
    }

    public func read(_ path: String) throws -> String {
        let url = try CodeWorkspace(root: memoryDir.path).resolve(Self.normalized(path))
        do { return try String(contentsOf: url, encoding: .utf8) } catch {
            throw CodeWorkspace.Failure.io("No note at \(path). Call memory_read without a path to list the notes.")
        }
    }

    public func write(_ path: String, content: String) throws {
        try ensure(memoryDir)
        let rel = Self.normalized(path)
        let url = try CodeWorkspace(root: memoryDir.path).resolve(rel)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(content.utf8).write(to: url, options: .atomic)
    }

    /// `notes` → `notes.md`; leading slashes removed.
    public static func normalized(_ path: String) -> String {
        var p = path.trimmingCharacters(in: .whitespacesAndNewlines)
        while p.hasPrefix("/") { p.removeFirst() }
        if (p as NSString).pathExtension.isEmpty { p += ".md" }
        return p
    }

    /// Tools `memory_read` (anyone) and `memory_write` (orchestrator, checked by `AppRouter`).
    public func handle(method: String, params: JSONValue) -> Result<JSONValue, AppSocketError>? {
        switch method {
        case "memory_read":
            guard let path = params["path"]?.stringValue, !path.isEmpty else {
                return .success(["files": .array(list().map { .string($0) })])
            }
            do { return .success(.string(try read(path))) } catch { return .failure(AppSocketError("\(error)")) }
        case "memory_write":
            guard let path = params["path"]?.stringValue, !path.isEmpty, let content = params["content"]?.stringValue else {
                return .failure(AppSocketError("path and content are required"))
            }
            do {
                try write(path, content: content)
                return .success(["written": .string(Self.normalized(path))])
            } catch {
                return .failure(AppSocketError("\(error)"))
            }
        default:
            return nil
        }
    }

    // MARK: - Review criteria

    /// Criteria of one review lens, note `review/<lens>.md`. Written with the default list the first time, so the user
    /// (and the orchestrator, with memory_write) can edit or grow it; an empty note falls back to the default.
    public func reviewCriteria(_ lens: ReviewLens) -> String {
        if let text = try? read(lens.notePath) {
            let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return t.isEmpty ? lens.defaultCriteria : t
        }
        try? write(lens.notePath, content: "# Review criteria: \(lens.title)\n\n" + lens.defaultCriteria + "\n")
        return lens.defaultCriteria
    }

    /// Writes the default note of every lens that has none yet.
    public func seedReviewCriteria() {
        for lens in ReviewLens.allCases { _ = reviewCriteria(lens) }
    }

    // MARK: - Instructions and daily summaries

    public var instructions: String {
        ((try? String(contentsOf: instructionsURL, encoding: .utf8)) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public func setInstructions(_ text: String) throws {
        try ensure(base)
        try Data(text.utf8).write(to: instructionsURL, options: .atomic)
    }

    public static func day(_ date: Date, timeZone: TimeZone = .current) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = timeZone
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: date)
    }

    /// Appends a handoff summary to today's file; returns its URL.
    @discardableResult
    public func appendDaily(_ summary: String, at date: Date = Date(), timeZone: TimeZone = .current) throws -> URL {
        try ensure(dailyDir)
        let url = dailyDir.appendingPathComponent(Self.day(date, timeZone: timeZone) + ".md")
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = timeZone
        f.dateFormat = "HH:mm"
        let block = "## Handoff \(f.string(from: date))\n\n" + summary.trimmingCharacters(in: .whitespacesAndNewlines) + "\n\n"
        if let h = FileHandle(forWritingAtPath: url.path) {
            h.seekToEndOfFile(); h.write(Data(block.utf8)); try? h.close()
        } else {
            try Data(block.utf8).write(to: url)
        }
        return url
    }

    /// Extra lines for the orchestrator's role: the user's instructions and the list of notes.
    public func roleAddendum() -> String {
        var parts: [String] = []
        let ins = instructions
        if !ins.isEmpty { parts.append("Project instructions from the user (follow them):\n" + ins) }
        let notes = list()
        if !notes.isEmpty {
            parts.append("Project notes (read with memory_read when relevant): " + notes.joined(separator: ", ") + ".")
        }
        parts.append("Keep durable facts and decisions about this project in notes with memory_write (one file per subject), "
            + "so a later session does not have to ask the user again.")
        return parts.joined(separator: "\n\n")
    }
}
