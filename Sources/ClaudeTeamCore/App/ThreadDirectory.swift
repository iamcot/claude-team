import Foundation

/// Thread-safe map thread id → project and mode, read from socket threads (permission policy, rules).
public final class ThreadDirectory: @unchecked Sendable {
    public struct Info: Equatable, Sendable {
        public var projectId: String
        public var mode: ThreadMode
    }

    private let lock = NSLock()
    private var infos: [String: Info] = [:]

    public init() {}

    public func register(threadId: String, projectId: String, mode: ThreadMode) {
        lock.lock(); infos[threadId] = Info(projectId: projectId, mode: mode); lock.unlock()
    }

    public func info(_ threadId: String) -> Info? {
        lock.lock(); defer { lock.unlock() }
        return infos[threadId]
    }

    /// Project of any session: orchestrator (`orch:<id>`) or a registered child thread.
    public func projectId(of threadId: String) -> String? {
        ThreadIdentity.projectId(ofOrchestrator: threadId) ?? info(threadId)?.projectId
    }

    /// Role policy for `PermissionBroker`: orchestrator and research threads never edit files.
    public func policy(threadId: String, toolName: String, input: JSONValue = [:]) -> String? {
        if let reason = ThreadIdentity.rolePolicy(threadId: threadId, toolName: toolName, input: input) { return reason }
        if info(threadId)?.mode == .research, ThreadIdentity.fileEditTools.contains(toolName) {
            return "This is a read-only research thread: do not edit files. Report what should change instead."
        }
        return nil
    }
}
