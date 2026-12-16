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
