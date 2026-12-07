import Foundation

/// "Check system": each step says what is wrong and how to fix it. Runs off the main thread.
public enum Diagnostics {
    public enum Status: String, Sendable { case ok, warning, failed }

    public struct Check: Identifiable, Sendable {
        public var id: String { name + "|" + detail }
        public var name: String
        public var status: Status
        public var detail: String
        /// How to fix it (empty when ok).
        public var fix: String

        public init(_ name: String, _ status: Status, _ detail: String, fix: String = "") {
            self.name = name
            self.status = status
            self.detail = detail
            self.fix = fix
        }
    }

    /// What the app knows about itself (the checks cannot see its objects).
    public struct Context: Sendable {
        public var claudePath: String?
        public var mcpPath: String?
        public var socketPath: String?
        public var socketRunning: Bool
        public var databasePath: String
        public var monacoInstalled: Bool
        public var projectFolders: [String]
        /// Also run a short `claude -p` turn (uses a few tokens).
        public var liveTurn: Bool

        public init(claudePath: String?, mcpPath: String?, socketPath: String?, socketRunning: Bool,
                    databasePath: String, monacoInstalled: Bool, projectFolders: [String], liveTurn: Bool) {
            self.claudePath = claudePath
            self.mcpPath = mcpPath
            self.socketPath = socketPath
            self.socketRunning = socketRunning
            self.databasePath = databasePath
            self.monacoInstalled = monacoInstalled
            self.projectFolders = projectFolders
            self.liveTurn = liveTurn
        }
    }

    public static var appDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claudeteam", isDirectory: true)
    }

    public static func run(_ ctx: Context) -> [Check] {
        var out: [Check] = []
        out.append(claudeBinary(ctx.claudePath))
        if ctx.liveTurn, let claude = ctx.claudePath { out.append(liveTurn(claude)) }
        out.append(git())
        out.append(mcpBinary(ctx.mcpPath))
        out.append(socket(ctx))
        out.append(database(ctx.databasePath))
        out.append(appFolder())
        out.append(contentsOf: syncedFolders(ctx.projectFolders))
        out.append(ctx.monacoInstalled
                   ? Check("Code editor", .ok, "Monaco is installed.")
                   : Check("Code editor", .warning, "Monaco is not bundled: files open in the plain viewer.",
                           fix: "Run scripts/fetch_monaco.sh, then rebuild the app."))
        return out
    }

    // MARK: - Steps

    static func claudeBinary(_ path: String?) -> Check {
        guard let path else {
            return Check("claude", .failed, "The claude executable was not found.",
                         fix: "Install Claude Code (https://code.claude.com), or set its path in Settings → General.")
        }
        let r = Proc.run(path, ["--version"], timeout: 20)
        guard r.status == 0, !r.out.isEmpty else {
            return Check("claude", .failed, "\(path) did not answer --version: \(r.err.prefix(300))",
                         fix: "Run `\(path) --version` in Terminal. Reinstall Claude Code if it fails.")
        }
        return Check("claude", .ok, "\(r.out.trimmingCharacters(in: .whitespacesAndNewlines)) at \(path)")
    }

    /// One short turn: sign-in, network and proxy.
    static func liveTurn(_ claude: String) -> Check {
        let r = Proc.run(claude, ["-p", "Reply with the single word OK.", "--output-format", "json", "--max-turns", "1"],
                         cwd: NSTemporaryDirectory(), timeout: 90)
        if r.timedOut {
            return Check("Sign-in and network", .failed, "claude -p did not answer within 90 seconds.",
                         fix: "Check the proxy settings (env in ~/.claude/settings.json, HTTPS_PROXY) and that the company network or VPN is up.")
        }
        let json = (try? JSONSerialization.jsonObject(with: Data(r.out.utf8))) as? [String: Any]
        if r.status == 0, let json, (json["is_error"] as? Bool) != true {
            var detail = "A short turn succeeded"
            if let cost = json["total_cost_usd"] as? Double { detail += String(format: " ($%.4f)", cost) }
            return Check("Sign-in and network", .ok, detail + ".")
        }
        let message = (json?["result"] as? String) ?? (r.err.isEmpty ? r.out : r.err)
        return Check("Sign-in and network", .failed, String(message.prefix(400)),
                     fix: "Run `claude` once in Terminal to sign in, and check the proxy configuration (ANTHROPIC_BASE_URL, HTTPS_PROXY).")
    }

    static func git() -> Check {
        let r = Proc.run("/usr/bin/env", ["git", "--version"], timeout: 20)
        guard r.status == 0 else {
            return Check("git", .failed, "git is not available.",
                         fix: "Install the Command Line Tools: run `xcode-select --install` in Terminal.")
        }
        return Check("git", .ok, r.out.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    static func mcpBinary(_ path: String?) -> Check {
        guard let path, FileManager.default.isExecutableFile(atPath: path) else {
            return Check("claudeteam-mcp", .failed, "The MCP helper was not found next to the app.",
                         fix: "Reinstall the app (the helper is in ClaudeTeam.app/Contents/MacOS).")
        }
        return Check("claudeteam-mcp", .ok, path)
    }

    static func socket(_ ctx: Context) -> Check {
        guard ctx.socketRunning, let path = ctx.socketPath else {
            return Check("App socket", .failed, "The socket for claudeteam-mcp is not running.",
                         fix: "Quit and reopen the app. If it keeps failing, delete ~/.claudeteam/run and reopen.")
        }
        let mode = permissions(path)
        if let mode, mode & 0o077 != 0 {
            return Check("App socket", .warning, "\(path) is readable by other users (mode \(String(mode, radix: 8))).",
                         fix: "Quit the app and delete ~/.claudeteam/run; it is recreated with private permissions.")
        }
        return Check("App socket", .ok, path)
    }

    static func database(_ path: String) -> Check {
        do {
            let db = try Database(path: path)
            let v = try db.schemaVersion()
            if v != Schema.migrations.count {
                return Check("Database", .warning, "Schema version \(v), expected \(Schema.migrations.count).",
                             fix: "Reopen the app to apply migrations. A newer version may have written this database.")
            }
            return Check("Database", .ok, "\(path) (schema v\(v))")
        } catch {
            return Check("Database", .failed, "Could not open \(path): \(error)",
                         fix: "Check that ~/.claudeteam is writable. Move app.db aside to start over (threads are lost, chats stay in claude's transcripts).")
        }
    }

    static func appFolder() -> Check {
        let path = appDirectory.path
        guard let mode = permissions(path) else {
            return Check("~/.claudeteam", .failed, "The folder does not exist.", fix: "Reopen the app to create it.")
        }
        if mode & 0o077 != 0 {
            return Check("~/.claudeteam", .warning, "Other users can read it (mode \(String(mode, radix: 8))).",
                         fix: "Run `chmod 700 ~/.claudeteam` in Terminal.")
        }
        if let synced = syncProvider(path) {
            return Check("~/.claudeteam", .warning, "It is inside a \(synced) folder.",
                         fix: "Keep the app data out of synced folders: syncing the database or socket breaks them.")
        }
        return Check("~/.claudeteam", .ok, "Private (700).")
    }

    static func syncedFolders(_ folders: [String]) -> [Check] {
        folders.compactMap { f in
            syncProvider(f).map {
                Check("Project in \($0)", .warning, f,
                      fix: "Worktrees and git in a synced folder cause conflicts and slow syncing. Move the repository to a local folder such as ~/projects.")
            }
        }
    }

    /// iCloud Drive, Dropbox, OneDrive, Google Drive… (by path, symlinks resolved).
    public static func syncProvider(_ path: String) -> String? {
        let real = (path as NSString).resolvingSymlinksInPath
        let home = NSHomeDirectory()
        if real.hasPrefix(home + "/Library/Mobile Documents") { return "iCloud Drive" }
        if real.hasPrefix(home + "/Library/CloudStorage/") {
            let name = real.dropFirst((home + "/Library/CloudStorage/").count).split(separator: "/").first.map(String.init) ?? ""
            if name.hasPrefix("Dropbox") { return "Dropbox" }
            if name.hasPrefix("OneDrive") { return "OneDrive" }
            if name.hasPrefix("GoogleDrive") { return "Google Drive" }
            return "cloud storage"
        }
        if real.hasPrefix(home + "/Dropbox") { return "Dropbox" }
        // Desktop and Documents may sync to iCloud ("Desktop & Documents Folders"); not detectable by path alone.
        return nil
    }

    static func permissions(_ path: String) -> Int? {
        (try? FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int) ?? nil
    }

    // MARK: - Report and bundle

    public static func report(_ checks: [Check], appVersion: String, build: String?) -> String {
        var s = "ClaudeTeam \(appVersion)" + (build.map { " (\($0))" } ?? "") + "\n"
        s += "macOS \(ProcessInfo.processInfo.operatingSystemVersionString)\n"
        s += "Date \(ISO8601DateFormatter().string(from: Date()))\n\n"
        for c in checks {
            s += "[\(c.status.rawValue.uppercased())] \(c.name): \(c.detail)\n"
            if !c.fix.isEmpty { s += "    fix: \(c.fix)\n" }
        }
        return s
    }

    /// Masks values that look like secrets: keys named like token/key/secret/password, and credentials in URLs.
    public static func redact(_ settings: [String: String]) -> [String: String] {
        var out: [String: String] = [:]
        for (k, v) in settings {
            let lk = k.lowercased()
            if ["token", "key", "secret", "password", "auth"].contains(where: lk.contains) {
                out[k] = v.isEmpty ? "" : "<redacted>"
            } else {
                out[k] = redactURLCredentials(v)
            }
        }
        return out
    }

    /// `http://user:pass@host` → `http://<redacted>@host`.
    public static func redactURLCredentials(_ s: String) -> String {
        guard let schemeEnd = s.range(of: "://"), let at = s.range(of: "@", range: schemeEnd.upperBound..<s.endIndex)
        else { return s }
        let creds = s[schemeEnd.upperBound..<at.lowerBound]
        guard !creds.contains("/") else { return s }
        return s.replacingCharacters(in: schemeEnd.upperBound..<at.lowerBound, with: "<redacted>")
    }

    /// Writes the bundle folder (report, logs, redacted settings); the app zips it.
    public static func writeBundle(to folder: URL, report: String, settings: [String: String], log: DiagLog = .shared) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try report.write(to: folder.appendingPathComponent("checks.txt"), atomically: true, encoding: .utf8)
        let lines = redact(settings).sorted { $0.key < $1.key }.map { "\($0.key) = \($0.value)" }
        try lines.joined(separator: "\n").write(to: folder.appendingPathComponent("settings.txt"), atomically: true, encoding: .utf8)
        let logs = folder.appendingPathComponent("logs", isDirectory: true)
        try fm.createDirectory(at: logs, withIntermediateDirectories: true)
        for src in [log.fileURL, log.oldFileURL] where fm.fileExists(atPath: src.path) {
            try fm.copyItem(at: src, to: logs.appendingPathComponent(src.lastPathComponent))
        }
    }
}

/// Runs a process with a timeout, capturing output.
enum Proc {
    struct Result { var status: Int32; var out: String; var err: String; var timedOut: Bool }

    static func run(_ exe: String, _ args: [String], cwd: String? = nil, timeout: TimeInterval) -> Result {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = args
        if let cwd { p.currentDirectoryURL = URL(fileURLWithPath: cwd) }
        p.standardInput = FileHandle.nullDevice
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        do { try p.run() } catch { return Result(status: -1, out: "", err: error.localizedDescription, timedOut: false) }
        let done = DispatchSemaphore(value: 0)
        let o = Buffer(), e = Buffer()
        let group = DispatchGroup()
        group.enter()
        DispatchQueue.global().async { o.data = out.fileHandleForReading.readDataToEndOfFile(); group.leave() }
        group.enter()
        DispatchQueue.global().async { e.data = err.fileHandleForReading.readDataToEndOfFile(); group.leave() }
        DispatchQueue.global().async { p.waitUntilExit(); done.signal() }
        var timedOut = false
        if done.wait(timeout: .now() + timeout) == .timedOut {
            timedOut = true
            p.terminate()
            if done.wait(timeout: .now() + 3) == .timedOut {
                return Result(status: -1, out: "", err: "did not stop", timedOut: true)
            }
        }
        _ = group.wait(timeout: .now() + 3)
        return Result(status: p.terminationStatus, out: String(decoding: o.data, as: UTF8.self),
                      err: String(decoding: e.data, as: UTF8.self), timedOut: timedOut)
    }

    private final class Buffer: @unchecked Sendable { var data = Data() }
}
