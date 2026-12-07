import Foundation
import SQLite3

/// Giá trị một cột / tham số SQL.
public enum SQLValue: Equatable {
    case null
    case int(Int64)
    case double(Double)
    case text(String)

    public static func optText(_ s: String?) -> SQLValue { s.map { .text($0) } ?? .null }
    public static func optDate(_ d: Date?) -> SQLValue { d.map { .double($0.timeIntervalSince1970) } ?? .null }
}

/// Một hàng kết quả, truy cập theo tên cột.
public struct Row {
    public let values: [String: SQLValue]

    public func string(_ col: String) -> String? {
        if case .text(let s)? = values[col] { return s }
        return nil
    }
    public func int(_ col: String) -> Int64? {
        switch values[col] {
        case .int(let i)?: return i
        case .double(let d)?: return Int64(d)
        default: return nil
        }
    }
    public func double(_ col: String) -> Double? {
        switch values[col] {
        case .double(let d)?: return d
        case .int(let i)?: return Double(i)
        default: return nil
        }
    }
    public func date(_ col: String) -> Date? {
        double(col).map { Date(timeIntervalSince1970: $0) }
    }
}

public struct DatabaseError: Error, CustomStringConvertible {
    public let message: String
    public let sql: String
    public var description: String { "SQLite: \(message) [\(sql)]" }
}

private let SQLITE_TRANSIENT_DESTRUCTOR = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// Wrapper mỏng trên SQLite3 của hệ thống. Mọi truy cập đi qua một khoá nên dùng được từ nhiều luồng.
public final class Database {
    private var db: OpaquePointer?
    private let lock = NSRecursiveLock()

    /// Mở (hoặc tạo) DB ở `path`; `":memory:"` cho test. Bật WAL, foreign_keys, busy_timeout.
    public init(path: String) throws {
        if path != ":memory:" {
            let dir = (path as NSString).deletingLastPathComponent
            if !dir.isEmpty {
                try FileManager.default.createDirectory(
                    atPath: dir, withIntermediateDirectories: true,
                    attributes: [.posixPermissions: 0o700])
            }
        }
        var handle: OpaquePointer?
        let rc = sqlite3_open_v2(path, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil)
        guard rc == SQLITE_OK, let h = handle else {
            let msg = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "không mở được"
            if let handle { sqlite3_close(handle) }
            throw DatabaseError(message: msg, sql: "open \(path)")
        }
        db = h
        sqlite3_busy_timeout(h, 3000)
        try execute("PRAGMA foreign_keys = ON")
        if path != ":memory:" {
            _ = try query("PRAGMA journal_mode = WAL")
        }
    }

    deinit {
        if let db { sqlite3_close(db) }
    }

    public var lastInsertRowID: Int64 {
        lock.lock(); defer { lock.unlock() }
        return sqlite3_last_insert_rowid(db)
    }

    /// Số hàng bị ảnh hưởng bởi câu lệnh ghi gần nhất.
    public var changes: Int {
        lock.lock(); defer { lock.unlock() }
        return Int(sqlite3_changes(db))
    }

    /// Chạy một câu lệnh không cần kết quả.
    public func execute(_ sql: String, _ params: [SQLValue] = []) throws {
        _ = try run(sql, params, collect: false)
    }

    /// Chạy truy vấn, trả về mọi hàng.
    public func query(_ sql: String, _ params: [SQLValue] = []) throws -> [Row] {
        try run(sql, params, collect: true)
    }

    /// Chạy nhiều lệnh trong một transaction; ném lỗi thì rollback.
    public func transaction<T>(_ body: () throws -> T) throws -> T {
        lock.lock(); defer { lock.unlock() }
        try execute("BEGIN IMMEDIATE")
        do {
            let result = try body()
            try execute("COMMIT")
            return result
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    private func run(_ sql: String, _ params: [SQLValue], collect: Bool) throws -> [Row] {
        lock.lock(); defer { lock.unlock() }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let st = stmt else {
            throw DatabaseError(message: String(cString: sqlite3_errmsg(db)), sql: sql)
        }
        defer { sqlite3_finalize(st) }

        for (i, p) in params.enumerated() {
            let idx = Int32(i + 1)
            let rc: Int32
            switch p {
            case .null: rc = sqlite3_bind_null(st, idx)
            case .int(let v): rc = sqlite3_bind_int64(st, idx, v)
            case .double(let v): rc = sqlite3_bind_double(st, idx, v)
            case .text(let v): rc = sqlite3_bind_text(st, idx, v, -1, SQLITE_TRANSIENT_DESTRUCTOR)
            }
            if rc != SQLITE_OK {
                throw DatabaseError(message: String(cString: sqlite3_errmsg(db)), sql: sql)
            }
        }

        var rows: [Row] = []
        while true {
            let rc = sqlite3_step(st)
            if rc == SQLITE_ROW {
                guard collect else { continue }
                var dict: [String: SQLValue] = [:]
                let n = sqlite3_column_count(st)
                for c in 0..<n {
                    let name = String(cString: sqlite3_column_name(st, c))
                    switch sqlite3_column_type(st, c) {
                    case SQLITE_INTEGER: dict[name] = .int(sqlite3_column_int64(st, c))
                    case SQLITE_FLOAT: dict[name] = .double(sqlite3_column_double(st, c))
                    case SQLITE_TEXT: dict[name] = .text(String(cString: sqlite3_column_text(st, c)))
                    default: dict[name] = .null
                    }
                }
                rows.append(Row(values: dict))
            } else if rc == SQLITE_DONE {
                break
            } else {
                throw DatabaseError(message: String(cString: sqlite3_errmsg(db)), sql: sql)
            }
        }
        return rows
    }

    // MARK: - Migration

    /// Phiên bản schema hiện tại (0 nếu chưa có bảng).
    public func schemaVersion() throws -> Int {
        try execute("CREATE TABLE IF NOT EXISTS schema_version (version INTEGER NOT NULL)")
        let rows = try query("SELECT MAX(version) AS v FROM schema_version")
        return Int(rows.first?.int("v") ?? 0)
    }

    /// Áp các migration chưa chạy, theo thứ tự. `migrations[i]` đưa schema lên version i+1.
    /// Mỗi migration chạy trong transaction riêng cùng việc ghi version.
    public func migrate(_ migrations: [[String]]) throws {
        let current = try schemaVersion()
        guard current < migrations.count else { return }
        for v in current..<migrations.count {
            try transaction {
                for sql in migrations[v] { try execute(sql) }
                try execute("DELETE FROM schema_version")
                try execute("INSERT INTO schema_version (version) VALUES (?)", [.int(Int64(v + 1))])
            }
        }
    }
}
