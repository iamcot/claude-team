import Foundation

/// Chrome DevTools MCP (`chrome-devtools-mcp`) added to every session when the user turns it on in Settings, so threads
/// can read pages (ServiceNow…) in the user's own, already signed-in Chrome. Default connection is `--autoConnect`
/// (Chrome 144+, remote debugging switched on at chrome://inspect/#remote-debugging, Chrome asks the user to allow each
/// connection). `browserURL` is for a Chrome started with `--remote-debugging-port` and its own profile.
public struct ChromeDevToolsConfig: Sendable, Equatable {
    public static let serverName = "chrome-devtools"
    public static let toolPrefix = "mcp__chrome-devtools__"

    public var npxPath: String
    /// nil = `--autoConnect` to the user's running Chrome.
    public var browserURL: String?

    public init(npxPath: String, browserURL: String? = nil) {
        self.npxPath = npxPath
        self.browserURL = browserURL?.trimmingCharacters(in: .whitespaces).isEmpty == true ? nil : browserURL
    }

    /// Read-only tools allowed without a card. Clicking, typing, `evaluate_script`, uploads, emulation and
    /// network mocking are not listed, so they come to the app as permission cards.
    public static let readOnlyTools = [
        "list_pages", "select_page", "new_page", "navigate_page", "wait_for",
        "take_snapshot", "take_screenshot",
        "list_console_messages", "get_console_message",
        "list_network_requests", "get_network_request",
    ].map { toolPrefix + $0 }

    public var args: [String] {
        var a = ["-y", "chrome-devtools-mcp@latest", "--no-usage-statistics"]
        if let u = browserURL { a += ["--browserUrl", u] } else { a.append("--autoConnect") }
        return a
    }

    /// Entry of `mcpServers`. `PATH` gets npx's folder because `npx` starts `node` through `/usr/bin/env`
    /// and a GUI app has a minimal PATH.
    public var serverJSON: JSONValue {
        let dir = (npxPath as NSString).deletingLastPathComponent
        let path = [dir, "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"].joined(separator: ":")
        return [
            "command": .string(npxPath),
            "args": .array(args.map { JSONValue.string($0) }),
            "env": ["PATH": .string(path)],
        ]
    }

    /// `npx` of Node.js: Homebrew, nodejs.org installer, Volta, nvm (newest), else the login shell.
    public static func findNpx(home: String = NSHomeDirectory()) -> String? {
        let fm = FileManager.default
        var c = ["/opt/homebrew/bin/npx", "/usr/local/bin/npx", home + "/.volta/bin/npx"]
        let nvm = home + "/.nvm/versions/node"
        if let vs = try? fm.contentsOfDirectory(atPath: nvm) {
            c += vs.sorted { $0.compare($1, options: .numeric) == .orderedDescending }.map { "\(nvm)/\($0)/bin/npx" }
        }
        if let p = c.first(where: { fm.isExecutableFile(atPath: $0) }) { return p }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/zsh")
        p.arguments = ["-lic", "command -v npx"]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return nil }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        let s = String(decoding: data, as: UTF8.self).split(separator: "\n").last.map(String.init) ?? ""
        return fm.isExecutableFile(atPath: s) ? s : nil
    }
}

/// Chrome just for Claude (user decision 2026-12-16: the `--autoConnect` prompts were annoying): the app starts Google
/// Chrome with its own profile (`~/.claudeteam/chrome-profile`) and a debugging port, and every session connects to it
/// with `--browserUrl`. It is a normal Chrome window; sign-ins made there (ServiceNow, Kibana…) stay in that profile.
/// One Chrome is shared by all sessions (chrome-devtools-mcp launching its own would clash on the profile lock).
/// Chrome 136+ refuses a debugging port on the default profile, hence the separate profile.
public enum ClaudeChrome {
    public static let port = 9333
    public static var browserURL: String { "http://127.0.0.1:\(port)" }

    public static func profileDirectory(home: String = NSHomeDirectory()) -> String {
        home + "/.claudeteam/chrome-profile"
    }

    /// Google Chrome.app in /Applications or ~/Applications.
    public static func appPath(home: String = NSHomeDirectory()) -> String? {
        ["/Applications/Google Chrome.app", home + "/Applications/Google Chrome.app"]
            .first { FileManager.default.fileExists(atPath: $0) }
    }

    /// Something listens on the port (connect to 127.0.0.1 is instant when nothing does).
    public static func isRunning() -> Bool {
        #if canImport(Darwin)
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = in_port_t(UInt16(port).bigEndian)
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        let r = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        return r == 0
        #else
        return false
        #endif
    }

    /// Arguments for `open`: a new Chrome instance with the Claude profile and the debugging port.
    public static func openArguments(appPath: String, background: Bool, home: String = NSHomeDirectory()) -> [String] {
        (background ? ["-g"] : []) + ["-na", appPath, "--args",
         "--user-data-dir=\(profileDirectory(home: home))", "--remote-debugging-port=\(port)",
         "--no-first-run", "--no-default-browser-check"]
    }

    /// Starts Claude's Chrome unless it already runs; when it runs and `bringToFront`, shows it. Through `open` so
    /// Chrome is not a child of the app. Returns an error message, or nil.
    @discardableResult
    public static func start(bringToFront: Bool) -> String? {
        #if os(macOS)
        guard let app = appPath() else { return "Google Chrome was not found in Applications." }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        if isRunning() {
            guard bringToFront else { return nil }
            // A new window in the running Claude Chrome (same profile, so it goes to that instance).
            p.arguments = ["-na", app, "--args", "--user-data-dir=\(profileDirectory())", "--new-window"]
        } else {
            try? FileManager.default.createDirectory(atPath: profileDirectory(), withIntermediateDirectories: true,
                                                     attributes: [.posixPermissions: 0o700])
            p.arguments = openArguments(appPath: app, background: !bringToFront)
        }
        do { try p.run() } catch { return "Could not start Chrome: \(error.localizedDescription)" }
        return nil
        #else
        return "Chrome is only supported on macOS."
        #endif
    }
}
