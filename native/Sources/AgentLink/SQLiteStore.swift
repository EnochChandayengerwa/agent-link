import Foundation
import CSQLite

struct StoreError: Error, CustomStringConvertible {
    let message: String
    var description: String { message }
}

struct SQLiteStore {
    private let db: OpaquePointer
    private let lock = NSRecursiveLock()

    init(path: String) throws {
        var handle: OpaquePointer?
        guard sqlite3_open_v2(path, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK,
              let handle else {
            let message = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "unable to open SQLite database"
            if let handle { sqlite3_close(handle) }
            throw StoreError(message: message)
        }
        db = handle
        sqlite3_busy_timeout(handle, 5000)
        try execute("PRAGMA journal_mode=WAL; PRAGMA synchronous=FULL; PRAGMA foreign_keys=ON;")
        try transaction {
        try execute("""
        CREATE TABLE IF NOT EXISTS agents (
          id TEXT PRIMARY KEY, name TEXT NOT NULL, harness TEXT NOT NULL,
          workspace TEXT NOT NULL, session_id TEXT NOT NULL DEFAULT '',
          capabilities_json TEXT NOT NULL DEFAULT '[]', status TEXT NOT NULL,
          last_seen INTEGER NOT NULL
        );
        CREATE TABLE IF NOT EXISTS messages (
          id TEXT PRIMARY KEY, from_id TEXT NOT NULL, to_id TEXT NOT NULL,
          text TEXT NOT NULL, task_id TEXT, thread_id TEXT, reply_to TEXT,
          context_json TEXT NOT NULL DEFAULT '[]', created INTEGER NOT NULL,
          delivered INTEGER, delivered_session TEXT, acknowledged INTEGER,
          attempts INTEGER NOT NULL DEFAULT 0, next_attempt INTEGER NOT NULL DEFAULT 0,
          idempotency_key TEXT UNIQUE
        );
        CREATE INDEX IF NOT EXISTS messages_inbox ON messages(to_id, acknowledged, next_attempt, created);
        CREATE TABLE IF NOT EXISTS tasks (
          id TEXT PRIMARY KEY, title TEXT NOT NULL, description TEXT NOT NULL,
          created_by TEXT NOT NULL, assignee TEXT, status TEXT NOT NULL,
          created INTEGER NOT NULL, updated INTEGER NOT NULL, workspace TEXT NOT NULL
        );
        CREATE TABLE IF NOT EXISTS task_notes (
          id INTEGER PRIMARY KEY AUTOINCREMENT, task_id TEXT NOT NULL,
          agent TEXT NOT NULL, text TEXT NOT NULL, created INTEGER NOT NULL
        );
        """)
        // Upgrade the on-disk V1 schema in place. The wire contract stays
        // compatible while new session and message metadata remain optional.
        try ensureColumn("agents", "role", "TEXT NOT NULL DEFAULT ''")
        try ensureColumn("agents", "session_id", "TEXT NOT NULL DEFAULT ''")
        try ensureColumn("agents", "capabilities_json", "TEXT NOT NULL DEFAULT '[]'")
        try ensureColumn("messages", "thread_id", "TEXT")
        try ensureColumn("messages", "reply_to", "TEXT")
        try ensureColumn("messages", "context_json", "TEXT NOT NULL DEFAULT '[]'")
        try ensureColumn("messages", "delivered_session", "TEXT")
        try ensureColumn("messages", "idempotency_key", "TEXT")
        try ensureColumn("messages", "expects_reply", "INTEGER NOT NULL DEFAULT 0")
        try ensureColumn("messages", "reply_due", "INTEGER")
        try ensureColumn("messages", "reply_timeout", "INTEGER NOT NULL DEFAULT 180000")
        try ensureColumn("messages", "reply_reminders", "INTEGER NOT NULL DEFAULT 0")
        try ensureColumn("messages", "request_cancelled", "INTEGER NOT NULL DEFAULT 0")
        try ensureColumn("messages", "reply_stall_reported", "INTEGER NOT NULL DEFAULT 0")
        try ensureColumn("messages", "kind", "TEXT NOT NULL DEFAULT 'message'")
        try ensureColumn("messages", "request_id", "TEXT")
        try execute("CREATE UNIQUE INDEX IF NOT EXISTS messages_idempotency_key ON messages(idempotency_key) WHERE idempotency_key IS NOT NULL")
        try migrateCollaboration()
        }
    }

    func close() { lock.lock(); defer { lock.unlock() }; sqlite3_close(db) }

    private func ensureColumn(_ table: String, _ column: String, _ definition: String) throws {
        let columns = try rows("PRAGMA table_info(\(table))")
        guard !columns.contains(where: { $0["name"] as? String == column }) else { return }
        try execute("ALTER TABLE \(table) ADD COLUMN \(column) \(definition)")
    }

    private func migrateCollaboration() throws {
        try execute("""
        CREATE TABLE IF NOT EXISTS runs (
          id TEXT PRIMARY KEY NOT NULL, workspace TEXT NOT NULL, objective TEXT NOT NULL,
          created_by TEXT NOT NULL, created INTEGER NOT NULL
        );
        CREATE INDEX IF NOT EXISTS runs_workspace ON runs(workspace, created, id);
        """)
        // NULL keeps existing tasks independent of runs.
        try ensureColumn("tasks", "run_id", "TEXT REFERENCES runs(id)")
        try execute("""
        CREATE UNIQUE INDEX IF NOT EXISTS tasks_run_membership ON tasks(workspace, run_id, id);
        CREATE TABLE IF NOT EXISTS task_dependencies (
          workspace TEXT NOT NULL, run_id TEXT NOT NULL,
          task_id TEXT NOT NULL, prerequisite_id TEXT NOT NULL,
          PRIMARY KEY (task_id, prerequisite_id),
          CHECK (task_id <> prerequisite_id),
          FOREIGN KEY (workspace, run_id, task_id) REFERENCES tasks(workspace, run_id, id) ON DELETE CASCADE,
          FOREIGN KEY (workspace, run_id, prerequisite_id) REFERENCES tasks(workspace, run_id, id) ON DELETE RESTRICT
        );
        CREATE INDEX IF NOT EXISTS task_dependencies_prerequisite ON task_dependencies(prerequisite_id);
        CREATE TABLE IF NOT EXISTS artifacts (
          id TEXT PRIMARY KEY NOT NULL, workspace TEXT NOT NULL, run_id TEXT,
          created_by TEXT NOT NULL, kind TEXT NOT NULL, uri TEXT NOT NULL,
          title TEXT NOT NULL, checksum TEXT, metadata_json TEXT NOT NULL DEFAULT '{}',
          created INTEGER NOT NULL
        );
        CREATE INDEX IF NOT EXISTS artifacts_workspace_run ON artifacts(workspace, run_id, created);
        """)
    }

    func execute(_ sql: String, _ values: [Any?] = []) throws {
        lock.lock(); defer { lock.unlock() }
        if values.isEmpty {
            var errorMessage: UnsafeMutablePointer<CChar>?
            let status = sqlite3_exec(db, sql, nil, nil, &errorMessage)
            if status != SQLITE_OK {
                let message = errorMessage.map { String(cString: $0) } ?? String(cString: sqlite3_errmsg(db))
                if let errorMessage { sqlite3_free(errorMessage) }
                throw StoreError(message: message)
            }
            return
        }
        let statement = try prepare(sql, values)
        defer { sqlite3_finalize(statement) }
        while sqlite3_step(statement) == SQLITE_ROW { }
        try check(sqlite3_errcode(db))
    }

    func rows(_ sql: String, _ values: [Any?] = []) throws -> [[String: Any]] {
        lock.lock(); defer { lock.unlock() }
        let statement = try prepare(sql, values)
        defer { sqlite3_finalize(statement) }
        var result: [[String: Any]] = []
        while true {
            let status = sqlite3_step(statement)
            if status == SQLITE_DONE { break }
            guard status == SQLITE_ROW else { try check(status); break }
            var row: [String: Any] = [:]
            for index in 0..<sqlite3_column_count(statement) {
                guard let rawName = sqlite3_column_name(statement, index) else { continue }
                let name = String(cString: rawName)
                switch sqlite3_column_type(statement, index) {
                case SQLITE_INTEGER: row[name] = sqlite3_column_int64(statement, index)
                case SQLITE_FLOAT: row[name] = sqlite3_column_double(statement, index)
                case SQLITE_TEXT:
                    if let value = sqlite3_column_text(statement, index) { row[name] = String(cString: value) }
                case SQLITE_BLOB:
                    if let pointer = sqlite3_column_blob(statement, index) {
                        row[name] = Data(bytes: pointer, count: Int(sqlite3_column_bytes(statement, index)))
                    }
                default: row[name] = NSNull()
                }
            }
            result.append(row)
        }
        return result
    }

    func transaction<T>(immediate: Bool = true, _ body: () throws -> T) throws -> T {
        lock.lock(); defer { lock.unlock() }
        try execute(immediate ? "BEGIN IMMEDIATE" : "BEGIN")
        do { let value = try body(); try execute("COMMIT"); return value }
        catch { try? execute("ROLLBACK"); throw error }
    }

    private func prepare(_ sql: String, _ values: [Any?]) throws -> OpaquePointer {
        var statement: OpaquePointer?
        let status = sqlite3_prepare_v2(db, sql, -1, &statement, nil)
        guard status == SQLITE_OK, let statement else { try check(status); throw StoreError(message: "could not prepare statement") }
        for (offset, value) in values.enumerated() {
            let index = Int32(offset + 1)
            let bindStatus: Int32
            if value == nil || value is NSNull { bindStatus = sqlite3_bind_null(statement, index) }
            else if let value = value as? String {
                bindStatus = value.withCString { sqlite3_bind_text(statement, index, $0, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self)) }
            } else if let value = value as? Int64 { bindStatus = sqlite3_bind_int64(statement, index, value) }
            else if let value = value as? Int { bindStatus = sqlite3_bind_int64(statement, index, Int64(value)) }
            else if let value = value as? Double { bindStatus = sqlite3_bind_double(statement, index, value) }
            else { sqlite3_finalize(statement); throw StoreError(message: "unsupported SQLite bind value") }
            guard bindStatus == SQLITE_OK else { sqlite3_finalize(statement); try check(bindStatus); throw StoreError(message: "could not bind value") }
        }
        return statement
    }

    private func check(_ status: Int32) throws {
        guard status == SQLITE_OK || status == SQLITE_DONE || status == SQLITE_ROW else {
            throw StoreError(message: String(cString: sqlite3_errmsg(db)))
        }
    }
}
