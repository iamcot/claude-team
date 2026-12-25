import Foundation

public enum WikiError: Error, Equatable, LocalizedError {
    case needsSignIn
    case notSetUp
    case server(String)

    public var errorDescription: String? {
        switch self {
        case .needsSignIn: return "The wiki is not signed in."
        case .notSetUp: return "Claude Code has no wiki server yet."
        case .server(let s): return s
        }
    }

    /// Why a session has no wiki tools, from its `system/init`; nil when the server is there.
    public static func missing(in info: SystemInit) -> WikiError? {
        guard let s = info.mcpServers.first(where: { $0.name == WikiConfig.current.name }) else { return .notSetUp }
        return s.status == "needs-auth" ? .needsSignIn : nil
    }
}

/// The plain result list: only `claude` can reach the server, so a short session opens a wiki session (the server locks
/// its other tools until then) and makes one `kg_search` call. Its
/// raw result is the list; the process is stopped before the model writes anything about it.
public enum WikiSearch {
    public static let pageSize = 20

    static func prompt(_ query: String, offset: Int, limit: Int) -> String {
        let args: JSONValue = ["query": .string(query), "limit": .number(Double(limit)), "offset": .number(Double(offset))]
        return "First call \(WikiTools.newSession). Then call \(WikiTools.search) once, with the session_id it returned and "
            + "exactly these arguments, then stop:\n" + args.compactString()
    }

    public static func run(_ config: SessionConfig, query: String, offset: Int = 0, limit: Int = pageSize,
                           timeout: TimeInterval = 120) async throws -> WikiSearchPage {
        let host = SessionHost(config: config)
        let answer = Answer()
        host.onEvent = { ev in
            switch ev {
            case .systemInit(let info):
                if let e = WikiError.missing(in: info) { answer.set(.failure(e)) }
            case .assistant(let m):
                for case .toolUse(let id, WikiTools.search, _) in m.content { answer.calls.insert(id) }
            case .user(let m):
                for case .toolResult(let id, let text, let isError) in m.content where answer.calls.contains(id) {
                    // After a refused call Claude may correct it and call again: the error only counts at the end.
                    do {
                        if isError { throw WikiError.server(String(text.prefix(500))) }
                        answer.set(.success(try WikiParser.page(text)))
                    } catch { answer.refused = error }
                }
            case .result(let r):
                answer.set(.failure(answer.refused ?? WikiError.server(r.isError && !r.text.isEmpty ? r.text : "Claude did not run the search. Try again.")))
            default: break
            }
        }
        host.onStateChange = { s in
            if case .failed(let f) = s {
                if case .exited(let code, let tail) = f {
                    answer.set(.failure(WikiError.server("claude exited (code \(code)). \(tail)")))
                } else {
                    answer.set(.failure(WikiError.server("Could not start claude.")))
                }
            }
        }
        defer { host.stop(grace: 0) }
        try host.start()
        try host.send(prompt(query, offset: offset, limit: limit))
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { answer.set(.failure(WikiCLI.Failure.timedOut)) }
        return try await withTaskCancellationHandler {
            try await answer.value()
        } onCancel: {
            answer.set(.failure(CancellationError()))
        }
    }

    /// The first result wins. `calls` and `refused` are only used on the host's callback queue.
    private final class Answer: @unchecked Sendable {
        var calls = Set<String>()
        var refused: Error?
        private let lock = NSLock()
        private var result: Result<WikiSearchPage, Error>?
        private var waiter: CheckedContinuation<WikiSearchPage, Error>?

        func set(_ r: Result<WikiSearchPage, Error>) {
            lock.lock()
            guard result == nil else { lock.unlock(); return }
            result = r
            let w = waiter
            waiter = nil
            lock.unlock()
            w?.resume(with: r)
        }

        func value() async throws -> WikiSearchPage {
            try await withCheckedThrowingContinuation { c in
                lock.lock()
                if let result { lock.unlock(); c.resume(with: result); return }
                waiter = c
                lock.unlock()
            }
        }
    }
}
