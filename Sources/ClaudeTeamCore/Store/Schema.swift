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
