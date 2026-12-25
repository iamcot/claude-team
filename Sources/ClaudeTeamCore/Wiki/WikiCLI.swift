import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// The wiki's MCP server as the user's own `claude` knows it (user scope). Claude Code signs in, keeps the token in the
/// keychain and refreshes it; the app only runs `claude mcp …` and never sees the token.
public struct WikiCLI: Sendable {
    public enum Status: Equatable, Sendable {
        case connected
        case needsSignIn
        /// `claude` has no server with the wiki's name.
        case notSetUp
        /// No wiki in Settings.
        case noServer
        case failed(String)
    }

    public enum Failure: Error, Equatable, LocalizedError {
        case command(String)
        case timedOut

        public var errorDescription: String? {
            switch self {
            case .command(let s): return s.isEmpty ? "The claude command failed." : s
            case .timedOut: return "The claude command took too long."
            }
        }
    }

    public var claudePath: String
    /// Folder the commands run in (`~/.claudeteam/<name>`).
    public var folder: String
    public var server: WikiConfig

    public init(claudePath: String, folder: String, server: WikiConfig = .current) {
        self.claudePath = claudePath; self.folder = folder; self.server = server
    }

    // MARK: Commands

    /// `claude mcp get <name>` checks this server only (`mcp list` would also wait for all the others).
    /// `url`: the address Claude Code has for it.
    public func status() async -> (status: Status, url: String?) {
        guard server.isSet else { return (.noServer, nil) }
        do {
            let r = try await run(["mcp", "get", server.name], timeout: 60)
            return (Self.parseStatus(r.output), Self.serverURL(r.output))
        } catch {
            return (.failed(error.localizedDescription), nil)
        }
    }

    public func setUp() async throws {
        guard URL(string: server.url)?.host != nil else { throw Failure.command("Enter the server address in Settings ▸ Wiki first.") }
        try await check(["mcp", "add", "--scope", "user", "--transport", "http", server.name, server.url], timeout: 30)
    }

    /// Opens the company sign-in in the browser and waits until it is done. `claude mcp login` refuses to run without
    /// a terminal, so it gets a pseudo-terminal. `onPage`: the sign-in address, in case no browser opened. It holds
    /// one-time values: never log it.
    public func signIn(onPage: @escaping @Sendable (URL) -> Void) async throws {
        try await check(["mcp", "login", server.name], timeout: 600, terminal: true) { text in
            if let url = Self.signInPage(text) { onPage(url) }
        }
    }

    public func signOut() async throws {
        try await check(["mcp", "logout", server.name], timeout: 30)
    }

    private func check(_ args: [String], timeout: TimeInterval, terminal: Bool = false,
                       onOutput: (@Sendable (String) -> Void)? = nil) async throws {
        let r = try await run(args, timeout: timeout, terminal: terminal, onOutput: onOutput)
        guard r.status == 0 else { throw Failure.command(Self.message(r.output)) }
    }

    // MARK: Reading the output

    static func parseStatus(_ output: String) -> Status {
        let text = plain(output)
        if text.localizedCaseInsensitiveContains("No MCP server named") { return .notSetUp }
        let lines = text.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        guard let line = lines.first(where: { $0.hasPrefix("Status:") }) else {
            return .failed(message(output))
        }
        let issue = lines.first { $0.hasPrefix("Issue:") }.map { String($0.dropFirst(6)).trimmingCharacters(in: .whitespaces) }
        let low = line.lowercased()
        if low.contains("needs authentication") || (issue ?? low).contains("401") { return .needsSignIn }
        if low.hasSuffix(" connected") && !low.contains("not connected") { return .connected }
        return .failed(message(issue ?? String(line.dropFirst(7))))
    }

    /// The `URL:` line of `claude mcp get`.
    static func serverURL(_ output: String) -> String? {
        let line = plain(output).components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.first { $0.hasPrefix("URL:") }
        guard let url = line.map({ $0.dropFirst(4).trimmingCharacters(in: .whitespaces) }), URL(string: url)?.host != nil else { return nil }
        return url
    }

    /// First complete web address in the output of `claude mcp login`.
    static func signInPage(_ output: String) -> URL? {
        guard let r = output.range(of: "https?://[^\\s\\x1b\\x07]+(?=[\\s\\x1b\\x07])", options: .regularExpression) else { return nil }
        return URL(string: String(output[r]))
    }

    /// Terminal control codes removed.
    static func plain(_ s: String) -> String {
        s.replacingOccurrences(of: "\\x1b\\][^\\x07\\x1b]*(\\x07|\\x1b\\\\)", with: "", options: .regularExpression)
            .replacingOccurrences(of: "\\x1b\\[[0-9;?]*[A-Za-z]", with: "", options: .regularExpression)
            .replacingOccurrences(of: "\r", with: "")
    }

    /// The end of the output, for an error text. Web addresses are left out: sign-in addresses hold one-time values.
    static func message(_ output: String) -> String {
        let text = plain(output).replacingOccurrences(of: "https?://\\S+", with: "(link)", options: .regularExpression)
        let lines = text.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        return String(lines.suffix(3).joined(separator: "\n").suffix(500))
    }

    // MARK: Running

    struct Output: Sendable { var status: Int32; var output: String }

    func run(_ args: [String], timeout: TimeInterval, terminal: Bool = false,
             onOutput: (@Sendable (String) -> Void)? = nil) async throws -> Output {
        var env = SessionConfig(executable: claudePath, cwd: folder).processEnvironment()
        if terminal, env["TERM"] == nil { env["TERM"] = "xterm-256color" }
        let command = Command(executable: claudePath, args: args, cwd: folder, environment: env, terminal: terminal, onOutput: onOutput)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { command.start(timeout: timeout, $0) }
        } onCancel: {
            command.stop(CancellationError())
        }
    }

    /// One process, its output (stdout and stderr together) and one answer.
    private final class Command: @unchecked Sendable {
        private let process = Process()
        private let terminal: Bool
        private let onOutput: (@Sendable (String) -> Void)?
        private let lock = NSLock()
        private var data = Data()
        private var continuation: CheckedContinuation<Output, Error>?
        private var stopped: Error?
        private var pipe: Pipe?

        init(executable: String, args: [String], cwd: String, environment: [String: String], terminal: Bool,
             onOutput: (@Sendable (String) -> Void)?) {
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = args
            process.currentDirectoryURL = URL(fileURLWithPath: cwd)
            process.environment = environment
            self.terminal = terminal
            self.onOutput = onOutput
        }

        func start(timeout: TimeInterval, _ c: CheckedContinuation<Output, Error>) {
            lock.lock()
            if let stopped { lock.unlock(); c.resume(throwing: stopped); return }
            continuation = c
            let readFd: Int32
            var childSide: FileHandle?
            if terminal {
                let master = posix_openpt(O_RDWR | O_NOCTTY)
                guard master >= 0, grantpt(master) == 0, unlockpt(master) == 0, let name = ptsname(master) else {
                    if master >= 0 { close(master) }
                    lock.unlock()
                    finish(.failure(Failure.command("Could not open a terminal for claude.")))
                    return
                }
                readFd = master
                let child = open(name, O_RDWR | O_NOCTTY)
                // The browser that claude starts must not inherit our side.
                _ = fcntl(master, F_SETFD, FD_CLOEXEC)
                let h = FileHandle(fileDescriptor: child, closeOnDealloc: true)
                childSide = h
                process.standardInput = h
                process.standardOutput = h
                process.standardError = h
            } else {
                let p = Pipe()
                pipe = p
                readFd = dup(p.fileHandleForReading.fileDescriptor)
                process.standardInput = FileHandle.nullDevice
                process.standardOutput = p
                process.standardError = p
            }
            process.terminationHandler = { [self] p in
                // A moment for the last output to be read. Not until the end of the stream: a browser started by
                // claude may keep it open.
                DispatchQueue.global().asyncAfter(deadline: .now() + 0.2) {
                    self.lock.lock()
                    let out = String(decoding: self.data, as: UTF8.self), err = self.stopped
                    self.lock.unlock()
                    self.finish(err.map { .failure($0) } ?? .success(Output(status: p.terminationStatus, output: out)))
                }
            }
            do { try process.run() } catch {
                close(readFd)
                lock.unlock()
                finish(.failure(error))
                return
            }
            lock.unlock()
            try? childSide?.close()
            try? pipe?.fileHandleForWriting.close()
            Thread.detachNewThread { [self] in read(readFd) }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { [weak self] in self?.stop(Failure.timedOut) }
        }

        private func read(_ fd: Int32) {
            var buf = [UInt8](repeating: 0, count: 8192)
            while true {
                let n = buf.withUnsafeMutableBytes { recvBytes(fd, $0) }
                if n < 0 && errno == EINTR { continue }
                if n <= 0 { break }
                lock.lock()
                data.append(contentsOf: buf[0..<n])
                let all = String(decoding: data, as: UTF8.self)
                lock.unlock()
                onOutput?(all)
            }
            close(fd)
        }

        private func recvBytes(_ fd: Int32, _ b: UnsafeMutableRawBufferPointer) -> Int {
            #if canImport(Darwin)
            return Darwin.read(fd, b.baseAddress, b.count)
            #else
            return Glibc.read(fd, b.baseAddress, b.count)
            #endif
        }

        func stop(_ error: Error) {
            lock.lock()
            let running = process.isRunning
            if stopped == nil { stopped = error }
            lock.unlock()
            guard running else { return }
            process.terminate()
            let p = process
            DispatchQueue.global().asyncAfter(deadline: .now() + 3) { if p.isRunning { kill(p.processIdentifier, SIGKILL) } }
        }

        private func finish(_ r: Result<Output, Error>) {
            lock.lock()
            let c = continuation
            continuation = nil
            lock.unlock()
            c?.resume(with: r)
        }
    }
}
