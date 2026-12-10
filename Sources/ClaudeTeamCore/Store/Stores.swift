import Foundation

private func projectFrom(_ r: Row) -> Project? {
    guard let id = r.string("id"), let name = r.string("name"), let folder = r.string("folder"),
          let c = r.date("created_at"), let u = r.date("updated_at") else { return nil }
    return Project(id: id, name: name, folder: folder,
                   orchestratorSessionId: r.string("orchestrator_session_id"),
                   model: r.string("model"), createdAt: c, updatedAt: u)
}

private func threadFrom(_ r: Row) -> ChatThread? {
    guard let id = r.string("id"), let pid = r.string("project_id"), let title = r.string("title"),
          let mode = r.string("mode").flatMap(ThreadMode.init(rawValue:)),
          let status = r.string("status").flatMap(ThreadStatus.init(rawValue:)),
          let c = r.date("created_at"), let u = r.date("updated_at") else { return nil }
    return ChatThread(id: id, projectId: pid, title: title, mode: mode, status: status,
                      sessionId: r.string("session_id"), worktreePath: r.string("worktree_path"),
                      branch: r.string("branch"), createdAt: c, updatedAt: u,
                      resolvedAt: r.date("resolved_at"), lastSummary: r.string("last_summary"),
                      model: r.string("model"), baseBranch: r.string("base_branch"),
                      engine: ThreadEngine.parse(r.string("engine")) ?? .claude)
}

/// CRUD bảng `projects`. Mỗi thao tác ghi đúng một hàng.
public final class ProjectStore {
    private let db: Database
    public init(db: Database) { self.db = db }

    public func insert(_ p: Project) throws {
        try db.execute("""
            INSERT INTO projects (id, name, folder, orchestrator_session_id, model, created_at, updated_at)
            VALUES (?, ?, ?, ?, ?, ?, ?)
            """, [.text(p.id), .text(p.name), .text(p.folder), .optText(p.orchestratorSessionId),
                  .optText(p.model), .optDate(p.createdAt), .optDate(p.updatedAt)])
    }

    public func get(id: String) throws -> Project? {
        try db.query("SELECT * FROM projects WHERE id = ?", [.text(id)]).first.flatMap(projectFrom)
    }

    public func list() throws -> [Project] {
        try db.query("SELECT * FROM projects ORDER BY created_at, id").compactMap(projectFrom)
    }

    public func rename(id: String, name: String) throws {
        try db.execute("UPDATE projects SET name = ?, updated_at = ? WHERE id = ?",
                       [.text(name), .optDate(Date()), .text(id)])
    }

    public func setModel(id: String, model: String?) throws {
        try db.execute("UPDATE projects SET model = ?, updated_at = ? WHERE id = ?",
                       [.optText(model), .optDate(Date()), .text(id)])
    }

    public func setOrchestratorSession(id: String, sessionId: String?) throws {
        try db.execute("UPDATE projects SET orchestrator_session_id = ?, updated_at = ? WHERE id = ?",
                       [.optText(sessionId), .optDate(Date()), .text(id)])
    }

    /// Xoá project khỏi DB (kèm thread, event, quyền qua ON DELETE CASCADE). Không đụng folder trên đĩa.
    public func delete(id: String) throws {
        try db.execute("DELETE FROM projects WHERE id = ?", [.text(id)])
    }
}

/// CRUD bảng `threads` và `thread_events`.
public final class ThreadStore {
    private let db: Database
    public init(db: Database) { self.db = db }

    public func insert(_ t: ChatThread) throws {
        try db.execute("""
            INSERT INTO threads (id, project_id, title, mode, status, session_id, worktree_path, branch,
                                 created_at, updated_at, resolved_at, last_summary, model, base_branch, engine)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """, [.text(t.id), .text(t.projectId), .text(t.title), .text(t.mode.rawValue),
                  .text(t.status.rawValue), .optText(t.sessionId), .optText(t.worktreePath),
                  .optText(t.branch), .optDate(t.createdAt), .optDate(t.updatedAt),
                  .optDate(t.resolvedAt), .optText(t.lastSummary), .optText(t.model),
                  .optText(t.baseBranch), .text(t.engine.rawValue)])
    }

    public func get(id: String) throws -> ChatThread? {
        try db.query("SELECT * FROM threads WHERE id = ?", [.text(id)]).first.flatMap(threadFrom)
    }

    public func list(projectId: String, status: ThreadStatus? = nil) throws -> [ChatThread] {
        if let status {
            return try db.query(
                "SELECT * FROM threads WHERE project_id = ? AND status = ? ORDER BY created_at, id",
                [.text(projectId), .text(status.rawValue)]).compactMap(threadFrom)
        }
        return try db.query("SELECT * FROM threads WHERE project_id = ? ORDER BY created_at, id",
                            [.text(projectId)]).compactMap(threadFrom)
    }

    /// Đổi status. `done` ghi `resolved_at`; rời khỏi `done` thì xoá `resolved_at`.
    public func setStatus(id: String, status: ThreadStatus) throws {
        let now = Date()
        let resolved: SQLValue = status == .done ? .optDate(now) : .null
        try db.execute("UPDATE threads SET status = ?, resolved_at = ?, updated_at = ? WHERE id = ?",
                       [.text(status.rawValue), resolved, .optDate(now), .text(id)])
    }

    public func setSession(id: String, sessionId: String?) throws {
        try db.execute("UPDATE threads SET session_id = ?, updated_at = ? WHERE id = ?",
                       [.optText(sessionId), .optDate(Date()), .text(id)])
    }

    public func setWorktree(id: String, path: String?, branch: String?) throws {
        try db.execute("UPDATE threads SET worktree_path = ?, branch = ?, updated_at = ? WHERE id = ?",
                       [.optText(path), .optText(branch), .optDate(Date()), .text(id)])
    }

    public func setModel(id: String, model: String?) throws {
        try db.execute("UPDATE threads SET model = ?, updated_at = ? WHERE id = ?",
                       [.optText(model), .optDate(Date()), .text(id)])
    }

    public func setTitle(id: String, title: String) throws {
        try db.execute("UPDATE threads SET title = ?, updated_at = ? WHERE id = ?",
                       [.text(title), .optDate(Date()), .text(id)])
    }

    public func setLastSummary(id: String, summary: String?) throws {
        try db.execute("UPDATE threads SET last_summary = ?, updated_at = ? WHERE id = ?",
                       [.optText(summary), .optDate(Date()), .text(id)])
    }

    public func delete(id: String) throws {
        try db.execute("DELETE FROM threads WHERE id = ?", [.text(id)])
    }

    // MARK: Events

    @discardableResult
    public func appendEvent(threadId: String, kind: ThreadEventKind, payloadJSON: String = "{}",
                            at: Date = Date()) throws -> Int64 {
        try db.execute("INSERT INTO thread_events (thread_id, at, kind, payload_json) VALUES (?, ?, ?, ?)",
                       [.text(threadId), .optDate(at), .text(kind.rawValue), .text(payloadJSON)])
        return db.lastInsertRowID
    }

    public func events(threadId: String) throws -> [ThreadEvent] {
        try db.query("SELECT * FROM thread_events WHERE thread_id = ? ORDER BY id", [.text(threadId)])
            .compactMap { r in
                guard let id = r.int("id"), let tid = r.string("thread_id"), let at = r.date("at"),
                      let kind = r.string("kind").flatMap(ThreadEventKind.init(rawValue:)),
                      let payload = r.string("payload_json") else { return nil }
                return ThreadEvent(id: id, threadId: tid, at: at, kind: kind, payloadJSON: payload)
            }
    }
}

/// Bảng `permissions`: các quy tắc "Luôn cho phép" theo project.
public final class PermissionStore {
    private let db: Database
    public init(db: Database) { self.db = db }

    public func set(projectId: String, toolPattern: String, decision: PermissionDecision) throws {
        try db.execute("""
            INSERT INTO permissions (project_id, tool_pattern, decision, created_at) VALUES (?, ?, ?, ?)
            ON CONFLICT(project_id, tool_pattern) DO UPDATE SET decision = excluded.decision
            """, [.text(projectId), .text(toolPattern), .text(decision.rawValue), .optDate(Date())])
    }

    public func decision(projectId: String, toolPattern: String) throws -> PermissionDecision? {
        try db.query("SELECT decision FROM permissions WHERE project_id = ? AND tool_pattern = ?",
                     [.text(projectId), .text(toolPattern)])
            .first?.string("decision").flatMap(PermissionDecision.init(rawValue:))
    }

    public func list(projectId: String) throws -> [PermissionRule] {
        try db.query("SELECT * FROM permissions WHERE project_id = ? ORDER BY tool_pattern",
                     [.text(projectId)]).compactMap { r in
            guard let pid = r.string("project_id"), let tp = r.string("tool_pattern"),
                  let d = r.string("decision").flatMap(PermissionDecision.init(rawValue:)),
                  let c = r.date("created_at") else { return nil }
            return PermissionRule(projectId: pid, toolPattern: tp, decision: d, createdAt: c)
        }
    }

    public func remove(projectId: String, toolPattern: String) throws {
        try db.execute("DELETE FROM permissions WHERE project_id = ? AND tool_pattern = ?",
                       [.text(projectId), .text(toolPattern)])
    }
}
