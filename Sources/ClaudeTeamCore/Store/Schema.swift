import Foundation

public enum Schema {
    /// `migrations[i]` đưa DB lên version i+1. Chỉ thêm vào cuối, không sửa migration cũ.
    public static let migrations: [[String]] = [
        // v1
        [
            """
            CREATE TABLE projects (
                id TEXT PRIMARY KEY,
                name TEXT NOT NULL,
                folder TEXT NOT NULL,
                orchestrator_session_id TEXT,
                model TEXT,
                created_at REAL NOT NULL,
                updated_at REAL NOT NULL
            )
            """,
            """
            CREATE TABLE threads (
                id TEXT PRIMARY KEY,
                project_id TEXT NOT NULL REFERENCES projects(id) ON DELETE CASCADE,
                title TEXT NOT NULL,
                mode TEXT NOT NULL CHECK (mode IN ('code','research')),
                status TEXT NOT NULL CHECK (status IN ('queued','running','needs_you','review_ready','done','failed')),
                session_id TEXT,
                worktree_path TEXT,
                branch TEXT,
                created_at REAL NOT NULL,
                updated_at REAL NOT NULL,
                resolved_at REAL,
                last_summary TEXT
            )
            """,
            "CREATE INDEX idx_threads_project ON threads(project_id, status)",
            """
            CREATE TABLE thread_events (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                thread_id TEXT NOT NULL REFERENCES threads(id) ON DELETE CASCADE,
                at REAL NOT NULL,
                kind TEXT NOT NULL,
                payload_json TEXT NOT NULL DEFAULT '{}'
            )
            """,
            "CREATE INDEX idx_thread_events_thread ON thread_events(thread_id, id)",
            """
            CREATE TABLE permissions (
                project_id TEXT NOT NULL REFERENCES projects(id) ON DELETE CASCADE,
                tool_pattern TEXT NOT NULL,
                decision TEXT NOT NULL CHECK (decision IN ('allow','deny')),
                created_at REAL NOT NULL,
                PRIMARY KEY (project_id, tool_pattern)
            )
            """,
        ],
        // v2: model riêng của từng thread (spawn_thread(model:) hoặc badge đổi model).
        [
            "ALTER TABLE threads ADD COLUMN model TEXT",
        ],
        // v3: cost and tokens of each finished turn (orchestrator and threads; thread_id is not a foreign key
        // because the orchestrator has no row in `threads`).
        [
            """
            CREATE TABLE usage (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                project_id TEXT NOT NULL REFERENCES projects(id) ON DELETE CASCADE,
                thread_id TEXT NOT NULL,
                session_id TEXT,
                at REAL NOT NULL,
                cost_usd REAL NOT NULL,
                cumulative_usd REAL,
                input_tokens INTEGER NOT NULL DEFAULT 0,
                output_tokens INTEGER NOT NULL DEFAULT 0,
                cache_read_tokens INTEGER NOT NULL DEFAULT 0,
                cache_creation_tokens INTEGER NOT NULL DEFAULT 0
            )
            """,
            "CREATE INDEX idx_usage_project ON usage(project_id, thread_id)",
            "CREATE INDEX idx_usage_session ON usage(session_id, id)",
        ],
        // v4: branch a work thread's worktree was created from (merge target when it is not main/master).
        [
            "ALTER TABLE threads ADD COLUMN base_branch TEXT",
        ],
        // v5: CLI running the thread (claude or codex).
        [
            "ALTER TABLE threads ADD COLUMN engine TEXT NOT NULL DEFAULT 'claude'",
        ],
        // v6: incidents (Incident tab): findings the threads record with the incident tools, as one JSON document.
        [
            """
            CREATE TABLE incidents (
                id TEXT PRIMARY KEY,
                project_id TEXT NOT NULL REFERENCES projects(id) ON DELETE CASCADE,
                jira_key TEXT,
                title TEXT NOT NULL,
                status TEXT NOT NULL CHECK (status IN ('investigating','solved')),
                hidden INTEGER NOT NULL DEFAULT 0,
                data_json TEXT NOT NULL DEFAULT '{}',
                created_at REAL NOT NULL,
                updated_at REAL NOT NULL
            )
            """,
            "CREATE INDEX idx_incidents_project ON incidents(project_id, jira_key)",
        ],
    ]

    /// Đường dẫn DB mặc định: `~/.claudeteam/app.db`.
    public static var defaultPath: String {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".claudeteam/app.db").path
    }
}

/// Mở DB và áp migration.
public func openAppDatabase(path: String = Schema.defaultPath) throws -> Database {
    let db = try Database(path: path)
    try db.migrate(Schema.migrations)
    return db
}
