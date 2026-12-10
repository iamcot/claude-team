import Foundation

public struct Project: Equatable, Identifiable {
    public var id: String
    public var name: String
    public var folder: String
    public var orchestratorSessionId: String?
    public var model: String?
    public var createdAt: Date
    public var updatedAt: Date

    public init(id: String = UUID().uuidString, name: String, folder: String,
                orchestratorSessionId: String? = nil, model: String? = nil,
                createdAt: Date = Date(), updatedAt: Date = Date()) {
        self.id = id; self.name = name; self.folder = folder
        self.orchestratorSessionId = orchestratorSessionId; self.model = model
        self.createdAt = createdAt; self.updatedAt = updatedAt
    }
}

public enum ThreadMode: String, Codable, CaseIterable, Sendable {
    case code, research
}

public enum ThreadStatus: String, Codable, CaseIterable, Sendable {
    case queued
    case running
    case needsYou = "needs_you"
    case reviewReady = "review_ready"
    case done
    case failed
}

/// Thread con của project (đặt tên `ChatThread` để không trùng `Foundation.Thread`).
public struct ChatThread: Equatable, Identifiable {
    public var id: String
    public var projectId: String
    public var title: String
    public var mode: ThreadMode
    public var status: ThreadStatus
    public var sessionId: String?
    public var worktreePath: String?
    public var branch: String?
    /// Branch the worktree was created from (the project folder's branch at spawn, or `base_branch`).
    public var baseBranch: String?
    public var createdAt: Date
    public var updatedAt: Date
    public var resolvedAt: Date?
    public var lastSummary: String?
    public var model: String?
    /// CLI running the thread (claude or codex); fixed at spawn.
    public var engine: ThreadEngine

    public init(id: String = UUID().uuidString, projectId: String, title: String,
                mode: ThreadMode = .code, status: ThreadStatus = .queued,
                sessionId: String? = nil, worktreePath: String? = nil, branch: String? = nil,
                createdAt: Date = Date(), updatedAt: Date = Date(),
                resolvedAt: Date? = nil, lastSummary: String? = nil, model: String? = nil,
                baseBranch: String? = nil, engine: ThreadEngine = .claude) {
        self.id = id; self.projectId = projectId; self.title = title
        self.engine = engine
        self.mode = mode; self.status = status; self.sessionId = sessionId
        self.worktreePath = worktreePath; self.branch = branch
        self.createdAt = createdAt; self.updatedAt = updatedAt
        self.resolvedAt = resolvedAt; self.lastSummary = lastSummary; self.model = model
        self.baseBranch = baseBranch
    }
}

/// Loại sự kiện ghi trong `thread_events` (không chứa nội dung chat).
public enum ThreadEventKind: String, Codable {
    case spawn, report
    case statusChange = "status_change"
    case permission
}

public struct ThreadEvent: Equatable {
    public var id: Int64
    public var threadId: String
    public var at: Date
    public var kind: ThreadEventKind
    public var payloadJSON: String
}

public enum PermissionDecision: String, Codable {
    case allow, deny
}

public struct PermissionRule: Equatable {
    public var projectId: String
    public var toolPattern: String
    public var decision: PermissionDecision
    public var createdAt: Date
}
