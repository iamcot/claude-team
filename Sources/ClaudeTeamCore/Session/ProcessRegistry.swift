import Foundation

/// Pid files of the `claude` processes the app started (`~/.claudeteam/run/pids/<pid>`), so that processes left
/// running when the app quit or crashed (they are re-parented and keep editing files while the app shows the thread
/// as failed) are stopped: at quit, and at the next launch. A pid is only killed when its command line still looks
/// like one of ours (`stream-json` and the app's permission tool or the EKX search tool), in case the pid was reused.
public enum ProcessRegistry {
    /// nil (tests, `swift run` tools): nothing is recorded.
    nonisolated(unsafe) public static var directory: URL?
    private static let lock = NSLock()
    static let signatures = [["stream-json", "mcp__claudeteam__permission_prompt"], ["stream-json", EKXTools.search]]

    public static func record(pid: Int32, tag: String) {
        guard let dir = directory, pid > 0 else { return }
        lock.lock(); defer { lock.unlock() }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        try? Data(tag.utf8).write(to: dir.appendingPathComponent("\(pid)"))
    }

    public static func remove(pid: Int32) {
        guard let dir = directory, pid > 0 else { return }
        lock.lock(); defer { lock.unlock() }
        try? FileManager.default.removeItem(at: dir.appendingPathComponent("\(pid)"))
    }

    /// Stops every recorded process that is still alive (SIGTERM, then SIGKILL after `wait` seconds) and clears the
    /// records. Returns the tags (thread ids) of the processes it stopped.
    @discardableResult
    public static func reapAll(wait: TimeInterval = 2) -> [String] {
        guard let dir = directory else { return [] }
        let files = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        var victims: [(Int32, String)] = []
        for name in files {
            let url = dir.appendingPathComponent(name)
            defer { try? FileManager.default.removeItem(at: url) }
            guard let pid = Int32(name), pid > 1, kill(pid, 0) == 0, isOurs(pid) else { continue }
            let tag = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
            kill(pid, SIGTERM)
            victims.append((pid, tag))
        }
        guard !victims.isEmpty else { return [] }
        let end = Date().addingTimeInterval(wait)
        while Date() < end, victims.contains(where: { kill($0.0, 0) == 0 }) { usleep(100_000) }
        for (pid, _) in victims where kill(pid, 0) == 0 { kill(pid, SIGKILL) }
        return victims.map(\.1)
    }

    /// The process's command line still has our session flags.
    static func isOurs(_ pid: Int32) -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/ps")
        p.arguments = ["-p", "\(pid)", "-o", "args="]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return false }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        let args = String(decoding: data, as: UTF8.self)
        return signatures.contains { $0.allSatisfy { args.contains($0) } }
    }
}
