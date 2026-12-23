import Foundation

/// Where the EKX sign-in is kept between launches.
public protocol EKXStateStore: Sendable {
    func load() -> OAuthState?
    /// nil removes it.
    func save(_ state: OAuthState?) throws
}

public enum EKXKeychainError: Error, LocalizedError {
    case notSaved

    public var errorDescription: String? {
        "The sign-in could not be saved in the Keychain, so you need to sign in again next time."
    }
}

/// Keeps the sign-in (tokens, client secret) in the login Keychain through `/usr/bin/security`.
/// The app is signed ad hoc: with the Keychain API, macOS would ask for permission again after every rebuild. Items
/// made by Apple's own tool stay readable without a question. Values go in through stdin, never as an argument.
/// `security -i` reads lines of at most 4096 bytes, so the state is split over several items.
public final class EKXKeychainStore: EKXStateStore, @unchecked Sendable {
    public typealias Runner = @Sendable (_ args: [String], _ stdin: String?) -> (status: Int32, output: String)

    static let chunkSize = 2000
    private let service: String
    private let run: Runner
    private let lock = NSLock()

    public init(service: String = "ClaudeTeam EKX", run: @escaping Runner = EKXKeychainStore.security) {
        self.service = service
        self.run = run
    }

    public func load() -> OAuthState? {
        lock.lock(); defer { lock.unlock() }
        return read()
    }

    public func save(_ state: OAuthState?) throws {
        lock.lock(); defer { lock.unlock() }
        var count = 0
        if let state {
            let enc = JSONEncoder()
            enc.dateEncodingStrategy = .secondsSince1970
            let parts = Self.split(try enc.encode(state).base64EncodedString(), generation: String(UUID().uuidString.prefix(8)))
            count = parts.count
            let lines = parts.enumerated().map { i, p in
                "add-generic-password -U -a \"part\(i)\" -s \"\(service)\" -w \"\(p)\"\n"
            }
            for line in lines { _ = run(["-i"], line) }
        }
        // Parts left over from a longer state.
        while run(["delete-generic-password", "-a", "part\(count)", "-s", service], nil).status == 0 { count += 1 }
        if state != nil, read()?.tokens != state?.tokens { throw EKXKeychainError.notSaved }
    }

    private func read() -> OAuthState? {
        var parts: [String] = []
        var total = 1
        while parts.count < total {
            let r = run(["find-generic-password", "-a", "part\(parts.count)", "-s", service, "-w"], nil)
            guard r.status == 0 else { return nil }
            let p = r.output.trimmingCharacters(in: .whitespacesAndNewlines)
            if parts.isEmpty {
                let f = p.split(separator: ".")
                guard f.count == 3, let n = Int(f[1]), n > 0, n < 100 else { return nil }
                total = n
            }
            parts.append(p)
        }
        guard let text = Self.join(parts), let data = Data(base64Encoded: text) else { return nil }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .secondsSince1970
        return try? dec.decode(OAuthState.self, from: data)
    }

    /// `<generation>.<number of parts>.<chunk>`; the generation tells parts of two saves apart.
    static func split(_ text: String, generation: String) -> [String] {
        let chars = Array(text)
        let chunks = stride(from: 0, to: chars.count, by: chunkSize).map { String(chars[$0..<min($0 + chunkSize, chars.count)]) }
        return chunks.map { "\(generation).\(chunks.count).\($0)" }
    }

    static func join(_ parts: [String]) -> String? {
        let fields = parts.map { $0.split(separator: ".").map(String.init) }
        guard let first = fields.first, fields.allSatisfy({ $0.count == 3 && $0[0] == first[0] && $0[1] == first[1] }),
              Int(first[1]) == parts.count else { return nil }
        return fields.map { $0[2] }.joined()
    }

    public static let security: Runner = { args, stdin in
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        p.arguments = args
        let input = Pipe(), output = Pipe()
        p.standardInput = input
        p.standardOutput = output
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return (-1, "") }
        if let stdin { input.fileHandleForWriting.write(Data(stdin.utf8)) }
        try? input.fileHandleForWriting.close()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, String(decoding: data, as: UTF8.self))
    }
}
