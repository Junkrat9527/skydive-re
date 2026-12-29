import Foundation
import SQLite3

private let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

public enum SQLiteLocalStoreError: Error, LocalizedError, Equatable {
    case open(String)
    case execute(String)
    case prepare(String)
    case step(String)
    case injectedFailure(String)

    public var errorDescription: String? {
        switch self {
        case .open(let message): return "SQLite 打开失败：\(message)"
        case .execute(let message): return "SQLite 执行失败：\(message)"
        case .prepare(let message): return "SQLite 预处理失败：\(message)"
        case .step(let message): return "SQLite 步骤失败：\(message)"
        case .injectedFailure(let message): return "SQLite 注入失败（测试回滚用）：\(message)"
        }
    }
}

public struct StoredAttachment: Codable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var chunkCount: Int
    public var totalBytes: Int
    public var createdAt: Double
}

public struct SQLiteStoredTask: Codable, Equatable, Sendable {
    public var id: String
    public var title: String
    public var prompt: String
    public var status: String
    public var dryRun: Bool
    public var steps: Int
    public var maxSteps: Int
    public var summary: String
    public var createdAt: Double
    public var updatedAt: Double
}

public struct SQLiteStoredNote: Codable, Equatable, Sendable {
    public var id: String
    public var title: String
    public var body: String
    public var fileName: String?
    public var taskID: String?
    public var includeInContext: Bool
    public var createdAt: Double
    public var updatedAt: Double
}

public struct SQLiteAuditEntry: Codable, Equatable, Sendable {
    public var id: String
    public var kind: String
    public var message: String
    public var createdAt: Double
}

public struct SQLiteToolEventRecord: Codable, Equatable, Sendable {
    public var id: String
    public var callID: String?
    public var name: String
    public var argumentsJSON: String
    public var resultJSON: String
    public var ok: Bool
    public var localEquivalent: Bool
    public var createdAt: Double
}

public struct SQLiteHistoryEntry: Codable, Equatable, Sendable {
    public var id: String
    public var sessionID: String
    public var role: String
    public var kind: String
    public var text: String
    public var createdAt: Double
    public var metadata: String

    public init(id: String, sessionID: String, role: String, kind: String, text: String, createdAt: Double, metadata: String = "{}") {
        self.id = id
        self.sessionID = sessionID
        self.role = role
        self.kind = kind
        self.text = text
        self.createdAt = createdAt
        self.metadata = metadata
    }
}

public struct SQLiteHistoryPage: Equatable, Sendable {
    public var sessionID: String?
    public var entries: [SQLiteHistoryEntry]
    public var total: Int
    public var limit: Int
    public var offset: Int
    public var hasMore: Bool
    public var nextPage: Int?
    public var revision: Int64

    public init(sessionID: String? = nil, entries: [SQLiteHistoryEntry] = [], total: Int = 0, limit: Int = 50, offset: Int = 0, hasMore: Bool = false, nextPage: Int? = nil, revision: Int64 = 0) {
        self.sessionID = sessionID
        self.entries = entries
        self.total = total
        self.limit = limit
        self.offset = offset
        self.hasMore = hasMore
        self.nextPage = nextPage
        self.revision = revision
    }
}

public struct SQLiteMemoryTask: Codable, Equatable, Sendable {
    public var id: String
    public var title: String
    public var prompt: String
    public var status: String
    public var payload: String
    public var updatedAt: Double

    public init(id: String, title: String = "", prompt: String = "", status: String = "", payload: String = "", updatedAt: Double = 0) {
        self.id = id
        self.title = title
        self.prompt = prompt
        self.status = status
        self.payload = payload
        self.updatedAt = updatedAt
    }
}

public struct SQLiteMemorySnapshot: Equatable, Sendable {
    public var revision: Int64
    public var lastUpdateID: String?
    public var nextTaskID: Int64?
    public var keyValues: [String: String]
    public var tasks: [SQLiteMemoryTask]

    public init(revision: Int64 = 0, lastUpdateID: String? = nil, nextTaskID: Int64? = nil, keyValues: [String: String] = [:], tasks: [SQLiteMemoryTask] = []) {
        self.revision = revision
        self.lastUpdateID = lastUpdateID
        self.nextTaskID = nextTaskID
        self.keyValues = keyValues
        self.tasks = tasks
    }
}

public struct MemoryUpdateResult: Equatable, Sendable {
    public static let statusApplied = "applied"
    public static let statusDuplicate = "duplicate"
    public static let statusStale = "stale"
    public static let statusConflict = "conflict"
    public static let statusBuffered = "buffered"
    public static let statusInvalid = "invalid"

    public var updateID: String?
    public var status: String
    public var revision: Int64
    public var message: String
    public var appliedTaskCount: Int
    public var deletedTaskCount: Int
    public var chunkCount: Int
    public var nextTaskID: Int64?
    public var localEquivalent: Bool

    public init(updateID: String? = nil, status: String, revision: Int64 = 0, message: String = "", appliedTaskCount: Int = 0, deletedTaskCount: Int = 0, chunkCount: Int = 0, nextTaskID: Int64? = nil, localEquivalent: Bool = true) {
        self.updateID = updateID
        self.status = status
        self.revision = revision
        self.message = message
        self.appliedTaskCount = appliedTaskCount
        self.deletedTaskCount = deletedTaskCount
        self.chunkCount = chunkCount
        self.nextTaskID = nextTaskID
        self.localEquivalent = localEquivalent
    }

    public var jsonValue: OfficialJSONValue {
        var object: [String: OfficialJSONValue] = [
            "status": .string(status),
            "revision": .number(Double(revision)),
            "message": .string(message),
            "applied_tasks": .number(Double(appliedTaskCount)),
            "deleted_tasks": .number(Double(deletedTaskCount)),
            "chunk_count": .number(Double(chunkCount)),
            "local_equivalent": .bool(localEquivalent)
        ]
        if let updateID { object["updateID"] = .string(updateID) }
        if let nextTaskID { object["nextTaskID"] = .number(Double(nextTaskID)) }
        return .object(object)
    }

    public func payloadJSONString() -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(jsonValue), let string = String(data: data, encoding: .utf8) else {
            return "{\"status\":\"\(status)\",\"local_equivalent\":true}"
        }
        return string
    }
}

public struct LocalMigrationReport: Codable, Equatable, Sendable {
    public var status: String
    public var message: String
    public var backupPath: String?
    public var tasksInserted: Int
    public var notesInserted: Int
    public var historyEntriesInserted: Int
    public var auditsInserted: Int
    public var totalInserted: Int
    public var skippedExisting: Int
    public var sourceFiles: [String]

    public init(
        status: String,
        message: String = "",
        backupPath: String? = nil,
        tasksInserted: Int = 0,
        notesInserted: Int = 0,
        historyEntriesInserted: Int = 0,
        auditsInserted: Int = 0,
        totalInserted: Int = 0,
        skippedExisting: Int = 0,
        sourceFiles: [String] = []
    ) {
        self.status = status
        self.message = message
        self.backupPath = backupPath
        self.tasksInserted = tasksInserted
        self.notesInserted = notesInserted
        self.historyEntriesInserted = historyEntriesInserted
        self.auditsInserted = auditsInserted
        self.totalInserted = totalInserted
        self.skippedExisting = skippedExisting
        self.sourceFiles = sourceFiles
    }

    public var succeeded: Bool { status == "ok" || status == "noop" }
}

/// 本地 SQLite 存储：公开 9 张任务库表名 + 本地扩展表（历史/笔记/附件/tool 事件/迁移日志）。
/// 全部数据仅本地落盘，不读取/不冒充官方数据库或官方服务。
public final class SQLiteLocalStore {
    public static let publicTableNames = [
        "state", "pending", "tasks", "files", "file_task_refs",
        "history_items", "file_item_refs", "history_blobs", "history_session"
    ]
    public static let localExtensionTableNames = [
        "history_sessions", "history_entries", "history_reply_state",
        "history_assistant_chunks", "history_message_chunks", "history_revisions", "task_meta", "note_files",
        "video_archive_progress", "attachments", "attachment_chunks", "attachment_transfers",
        "tool_events", "local_audit", "local_telemetry", "migration_log",
        "memory_state", "memory_updates", "memory_update_chunks", "memory_tasks"
    ]

    public let path: String
    private var db: OpaquePointer?
    private let lock = NSRecursiveLock()

    public init(path: String) throws {
        self.path = (path as NSString).expandingTildeInPath
        if path != ":memory:" {
            let dir = (self.path as NSString).deletingLastPathComponent
            if !dir.isEmpty {
                try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            }
        }
        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        let rc = sqlite3_open_v2(path == ":memory:" ? ":memory:" : self.path, &handle, flags, nil)
        guard rc == SQLITE_OK, let handle else {
            let message = handle.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "rc=\(rc)"
            if let handle { sqlite3_close(handle) }
            throw SQLiteLocalStoreError.open(message)
        }
        self.db = handle
        try exec("PRAGMA busy_timeout = 5000;")
        try exec("PRAGMA journal_mode = WAL;")
        try createSchema()
    }

    deinit {
        if let db { sqlite3_close(db) }
    }

    public static var defaultPath: String {
        let env = ProcessInfo.processInfo.environment["SKYDIVE_SQLITE"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return env.isEmpty ? (AppPaths.homeDirectory + "/.local/share/skydive-re/local.sqlite3") : env
    }

    // MARK: - 基础 SQL 封装

    private func createSchema() throws {
        let schema = """
        CREATE TABLE IF NOT EXISTS state (
            key TEXT PRIMARY KEY,
            value TEXT NOT NULL,
            updated_at REAL NOT NULL
        );
        CREATE TABLE IF NOT EXISTS pending (
            id TEXT PRIMARY KEY,
            kind TEXT,
            payload TEXT,
            created_at REAL NOT NULL
        );
        CREATE TABLE IF NOT EXISTS tasks (
            id TEXT PRIMARY KEY,
            title TEXT,
            prompt TEXT,
            status TEXT,
            dry_run INTEGER NOT NULL DEFAULT 0,
            steps INTEGER NOT NULL DEFAULT 0,
            max_steps INTEGER NOT NULL DEFAULT 1,
            summary TEXT,
            created_at REAL NOT NULL,
            updated_at REAL NOT NULL,
            payload TEXT
        );
        CREATE TABLE IF NOT EXISTS files (
            id TEXT PRIMARY KEY,
            name TEXT,
            path TEXT,
            mime TEXT,
            size INTEGER NOT NULL DEFAULT 0,
            created_at REAL NOT NULL,
            payload TEXT
        );
        CREATE TABLE IF NOT EXISTS file_task_refs (
            file_id TEXT NOT NULL,
            task_id TEXT NOT NULL,
            PRIMARY KEY (file_id, task_id)
        );
        CREATE TABLE IF NOT EXISTS history_items (
            id TEXT PRIMARY KEY,
            session_id TEXT,
            role TEXT,
            kind TEXT,
            text TEXT,
            created_at REAL NOT NULL,
            updated_at REAL NOT NULL,
            payload TEXT
        );
        CREATE TABLE IF NOT EXISTS file_item_refs (
            file_id TEXT NOT NULL,
            item_id TEXT NOT NULL,
            PRIMARY KEY (file_id, item_id)
        );
        CREATE TABLE IF NOT EXISTS history_blobs (
            id TEXT PRIMARY KEY,
            mime TEXT,
            size INTEGER NOT NULL DEFAULT 0,
            data BLOB,
            created_at REAL NOT NULL
        );
        CREATE TABLE IF NOT EXISTS history_session (
            id TEXT PRIMARY KEY,
            title TEXT,
            created_at REAL NOT NULL,
            updated_at REAL NOT NULL,
            payload TEXT
        );

        -- 以下为本地扩展表（部分表名来自公开线索，schema 为本地 clean-room 推断）
        CREATE TABLE IF NOT EXISTS history_sessions (
            id TEXT PRIMARY KEY,
            title TEXT,
            created_at REAL NOT NULL,
            updated_at REAL NOT NULL,
            metadata TEXT
        );
        CREATE TABLE IF NOT EXISTS history_entries (
            id TEXT PRIMARY KEY,
            session_id TEXT NOT NULL,
            role TEXT,
            text TEXT,
            created_at REAL NOT NULL,
            metadata TEXT
        );
        CREATE TABLE IF NOT EXISTS history_reply_state (
            session_id TEXT PRIMARY KEY,
            reply_id TEXT,
            status TEXT,
            updated_at REAL NOT NULL
        );
        CREATE TABLE IF NOT EXISTS history_assistant_chunks (
            id TEXT PRIMARY KEY,
            session_id TEXT,
            entry_id TEXT,
            chunk_index INTEGER NOT NULL DEFAULT 0,
            text TEXT,
            created_at REAL NOT NULL
        );
        CREATE TABLE IF NOT EXISTS history_message_chunks (
            id TEXT PRIMARY KEY,
            session_id TEXT,
            role TEXT,
            chunk_index INTEGER NOT NULL DEFAULT 0,
            text TEXT,
            created_at REAL NOT NULL
        );
        CREATE TABLE IF NOT EXISTS task_meta (
            task_id TEXT NOT NULL,
            key TEXT NOT NULL,
            value TEXT,
            updated_at REAL NOT NULL,
            PRIMARY KEY (task_id, key)
        );
        CREATE TABLE IF NOT EXISTS note_files (
            id TEXT PRIMARY KEY,
            title TEXT,
            file_name TEXT,
            body TEXT,
            task_id TEXT,
            include_in_context INTEGER NOT NULL DEFAULT 0,
            created_at REAL NOT NULL,
            updated_at REAL NOT NULL
        );
        CREATE TABLE IF NOT EXISTS video_archive_progress (
            id TEXT PRIMARY KEY,
            path TEXT,
            progress REAL NOT NULL DEFAULT 0,
            status TEXT,
            updated_at REAL NOT NULL
        );
        CREATE TABLE IF NOT EXISTS attachments (
            id TEXT PRIMARY KEY,
            name TEXT,
            transfer_id TEXT,
            size INTEGER NOT NULL DEFAULT 0,
            chunk_count INTEGER NOT NULL DEFAULT 0,
            status TEXT,
            created_at REAL NOT NULL,
            updated_at REAL NOT NULL,
            payload TEXT
        );
        CREATE TABLE IF NOT EXISTS attachment_chunks (
            attachment_id TEXT NOT NULL,
            chunk_index INTEGER NOT NULL,
            transfer_id TEXT,
            data TEXT,
            created_at REAL NOT NULL,
            PRIMARY KEY (attachment_id, chunk_index)
        );
        CREATE TABLE IF NOT EXISTS attachment_transfers (
            transfer_id TEXT PRIMARY KEY,
            attachment_id TEXT,
            status TEXT,
            next_index INTEGER NOT NULL DEFAULT 0,
            total_count INTEGER NOT NULL DEFAULT 0,
            updated_at REAL NOT NULL,
            error TEXT
        );
        CREATE TABLE IF NOT EXISTS tool_events (
            id TEXT PRIMARY KEY,
            call_id TEXT,
            name TEXT,
            arguments TEXT,
            result TEXT,
            ok INTEGER NOT NULL DEFAULT 0,
            local_equivalent INTEGER NOT NULL DEFAULT 1,
            created_at REAL NOT NULL
        );
        CREATE TABLE IF NOT EXISTS local_audit (
            id TEXT PRIMARY KEY,
            kind TEXT,
            message TEXT,
            created_at REAL NOT NULL
        );
        CREATE TABLE IF NOT EXISTS local_telemetry (
            id TEXT PRIMARY KEY,
            payload TEXT,
            created_at REAL NOT NULL
        );
        CREATE TABLE IF NOT EXISTS migration_log (
            id TEXT PRIMARY KEY,
            source TEXT,
            migrated_count INTEGER NOT NULL DEFAULT 0,
            status TEXT,
            message TEXT,
            created_at REAL NOT NULL
        );
        CREATE TABLE IF NOT EXISTS history_revisions (
            session_id TEXT PRIMARY KEY,
            revision INTEGER NOT NULL DEFAULT 0,
            updated_at REAL NOT NULL
        );
        CREATE TABLE IF NOT EXISTS memory_state (
            key TEXT PRIMARY KEY,
            value TEXT,
            updated_at REAL NOT NULL
        );
        CREATE TABLE IF NOT EXISTS memory_updates (
            update_id TEXT PRIMARY KEY,
            base_revision INTEGER,
            origin_event_id TEXT,
            result TEXT,
            error TEXT,
            raw TEXT,
            chunked INTEGER NOT NULL DEFAULT 0,
            chunk_count INTEGER NOT NULL DEFAULT 0,
            revision_after INTEGER,
            created_at REAL NOT NULL,
            updated_at REAL NOT NULL
        );
        CREATE TABLE IF NOT EXISTS memory_update_chunks (
            update_id TEXT NOT NULL,
            chunk_index INTEGER NOT NULL,
            chunk TEXT,
            created_at REAL NOT NULL,
            PRIMARY KEY (update_id, chunk_index)
        );
        CREATE TABLE IF NOT EXISTS memory_tasks (
            id TEXT PRIMARY KEY,
            title TEXT,
            prompt TEXT,
            status TEXT,
            payload TEXT,
            updated_at REAL NOT NULL
        );
        """
        try exec(schema)
        try migrateSchemaIfNeeded()
    }

    /// 兼容已存在的旧库：新表用 CREATE TABLE IF NOT EXISTS 补建，旧列按需 ALTER，最后更新 user_version。
    private func migrateSchemaIfNeeded() throws {
        var version: Int64 = 0
        try query("PRAGMA user_version") { stmt in
            version = sqlite3_column_int64(stmt, 0)
        }
        try ensureColumn(table: "history_entries", column: "metadata", definition: "TEXT")
        try ensureColumn(table: "attachments", column: "status", definition: "TEXT")
        try ensureColumn(table: "tool_events", column: "call_id", definition: "TEXT")
        if version < 2 {
            try exec("PRAGMA user_version = 2;")
        }
    }

    private func ensureColumn(table: String, column: String, definition: String) throws {
        var found = false
        try query("PRAGMA table_info(\(table))") { stmt in
            let name = text(stmt, 1) ?? ""
            if name == column { found = true }
        }
        if !found {
            try exec("ALTER TABLE \(table) ADD COLUMN \(column) \(definition);")
        }
    }

    public func schemaVersion() -> Int {
        var version: Int64 = 0
        try? query("PRAGMA user_version") { stmt in
            version = sqlite3_column_int64(stmt, 0)
        }
        return Int(version)
    }

    private func exec(_ sql: String) throws {
        lock.lock()
        defer { lock.unlock() }
        guard let db else { throw SQLiteLocalStoreError.open("数据库未打开") }
        var errorMessage: UnsafeMutablePointer<CChar>?
        let rc = sqlite3_exec(db, sql, nil, nil, &errorMessage)
        if rc != SQLITE_OK {
            let message = errorMessage.map { String(cString: $0) } ?? String(cString: sqlite3_errmsg(db))
            if let errorMessage { sqlite3_free(errorMessage) }
            throw SQLiteLocalStoreError.execute(message)
        }
    }

    private func bind(_ stmt: OpaquePointer, _ values: [Any?]) {
        for (offset, value) in values.enumerated() {
            let index = Int32(offset + 1)
            switch value {
            case nil:
                sqlite3_bind_null(stmt, index)
            case let value as String:
                sqlite3_bind_text(stmt, index, value, -1, sqliteTransient)
            case let value as Int:
                sqlite3_bind_int64(stmt, index, Int64(value))
            case let value as Int64:
                sqlite3_bind_int64(stmt, index, value)
            case let value as Bool:
                sqlite3_bind_int(stmt, index, value ? 1 : 0)
            case let value as Double:
                sqlite3_bind_double(stmt, index, value)
            case let value as Data:
                value.withUnsafeBytes { raw in
                    sqlite3_bind_blob(stmt, index, raw.baseAddress, Int32(value.count), sqliteTransient)
                }
            default:
                sqlite3_bind_text(stmt, index, String(describing: value), -1, sqliteTransient)
            }
        }
    }

    @discardableResult
    fileprivate func run(_ sql: String, _ values: [Any?] = []) throws -> Int {
        lock.lock()
        defer { lock.unlock() }
        guard let db else { throw SQLiteLocalStoreError.open("数据库未打开") }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw SQLiteLocalStoreError.prepare(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(stmt) }
        bind(stmt, values)
        let rc = sqlite3_step(stmt)
        guard rc == SQLITE_DONE || rc == SQLITE_ROW else {
            throw SQLiteLocalStoreError.step(String(cString: sqlite3_errmsg(db)))
        }
        return Int(sqlite3_changes(db))
    }

    fileprivate func query(_ sql: String, _ values: [Any?] = [], row: (OpaquePointer) -> Void) throws {
        lock.lock()
        defer { lock.unlock() }
        guard let db else { throw SQLiteLocalStoreError.open("数据库未打开") }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw SQLiteLocalStoreError.prepare(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(stmt) }
        bind(stmt, values)
        while true {
            let rc = sqlite3_step(stmt)
            if rc == SQLITE_ROW {
                row(stmt)
            } else if rc == SQLITE_DONE {
                break
            } else {
                throw SQLiteLocalStoreError.step(String(cString: sqlite3_errmsg(db)))
            }
        }
    }

    fileprivate func text(_ stmt: OpaquePointer, _ index: Int32) -> String? {
        guard let cString = sqlite3_column_text(stmt, index) else { return nil }
        return String(cString: cString)
    }

    private func insertIgnore(_ table: String, columns: [String], values: [Any?]) throws -> Bool {
        let placeholders = Array(repeating: "?", count: columns.count).joined(separator: ",")
        let sql = "INSERT OR IGNORE INTO \(table) (\(columns.joined(separator: ","))) VALUES (\(placeholders))"
        let changed = try run(sql, values)
        return changed > 0
    }

    // MARK: - 查询

    public func rowCount(table: String) throws -> Int {
        var count = 0
        try query("SELECT COUNT(*) FROM \(table)") { stmt in
            count = Int(sqlite3_column_int64(stmt, 0))
        }
        return count
    }

    public func tableNames() throws -> [String] {
        var names: [String] = []
        try query("SELECT name FROM sqlite_master WHERE type='table' ORDER BY name") { stmt in
            if let name = text(stmt, 0) { names.append(name) }
        }
        return names
    }

    public func stateValue(forKey key: String) -> String? {
        var value: String?
        try? query("SELECT value FROM state WHERE key = ? LIMIT 1", [key]) { stmt in
            value = text(stmt, 0)
        }
        return value
    }

    public func setStateValue(_ value: String, forKey key: String) throws {
        try run("INSERT INTO state (key, value, updated_at) VALUES (?, ?, ?) ON CONFLICT(key) DO UPDATE SET value=excluded.value, updated_at=excluded.updated_at", [key, value, Date().timeIntervalSince1970])
    }

    public func taskRecords(limit: Int = 500) -> [SQLiteStoredTask] {
        var result: [SQLiteStoredTask] = []
        try? query("SELECT id, title, prompt, status, dry_run, steps, max_steps, summary, created_at, updated_at FROM tasks ORDER BY updated_at DESC LIMIT ?", [max(0, limit)]) { stmt in
            result.append(SQLiteStoredTask(
                id: text(stmt, 0) ?? "",
                title: text(stmt, 1) ?? "",
                prompt: text(stmt, 2) ?? "",
                status: text(stmt, 3) ?? "",
                dryRun: sqlite3_column_int(stmt, 4) != 0,
                steps: Int(sqlite3_column_int64(stmt, 5)),
                maxSteps: Int(sqlite3_column_int64(stmt, 6)),
                summary: text(stmt, 7) ?? "",
                createdAt: sqlite3_column_double(stmt, 8),
                updatedAt: sqlite3_column_double(stmt, 9)
            ))
        }
        return result
    }

    public func noteRecords(limit: Int = 500) -> [SQLiteStoredNote] {
        var result: [SQLiteStoredNote] = []
        try? query("SELECT id, title, body, file_name, task_id, include_in_context, created_at, updated_at FROM note_files ORDER BY updated_at DESC LIMIT ?", [max(0, limit)]) { stmt in
            result.append(SQLiteStoredNote(
                id: text(stmt, 0) ?? "",
                title: text(stmt, 1) ?? "",
                body: text(stmt, 2) ?? "",
                fileName: text(stmt, 3),
                taskID: text(stmt, 4),
                includeInContext: sqlite3_column_int(stmt, 5) != 0,
                createdAt: sqlite3_column_double(stmt, 6),
                updatedAt: sqlite3_column_double(stmt, 7)
            ))
        }
        return result
    }

    public func auditEntries(limit: Int = 500) -> [SQLiteAuditEntry] {
        var result: [SQLiteAuditEntry] = []
        try? query("SELECT id, kind, message, created_at FROM local_audit ORDER BY created_at DESC LIMIT ?", [max(0, limit)]) { stmt in
            result.append(SQLiteAuditEntry(
                id: text(stmt, 0) ?? "",
                kind: text(stmt, 1) ?? "",
                message: text(stmt, 2) ?? "",
                createdAt: sqlite3_column_double(stmt, 3)
            ))
        }
        return result
    }

    @discardableResult
    public func saveAudit(kind: String, message: String, id: String = UUID().uuidString) -> String {
        let now = Date().timeIntervalSince1970
        _ = try? run("INSERT OR IGNORE INTO local_audit (id, kind, message, created_at) VALUES (?, ?, ?, ?)", [id, kind, message, now])
        return id
    }

    public func historyEntryCount(sessionID: String? = nil) -> Int {
        var count = 0
        if let sessionID, !sessionID.isEmpty {
            try? query("SELECT COUNT(*) FROM history_entries WHERE session_id = ?", [sessionID]) { stmt in count = Int(sqlite3_column_int64(stmt, 0)) }
        } else {
            try? query("SELECT COUNT(*) FROM history_entries") { stmt in count = Int(sqlite3_column_int64(stmt, 0)) }
        }
        return count
    }

    // MARK: - 运行时历史同步（本地 SQLite 等价，不接官方历史服务）

    private static let globalHistoryRevisionKey = "__all__"

    private func metadataJSONString(kind: String, metadata: [String: String]) -> String {
        var dict: [String: String] = metadata
        dict["kind"] = kind
        dict["local_equivalent"] = "true"
        let data = try? JSONSerialization.data(withJSONObject: dict, options: [.sortedKeys])
        return data.flatMap { String(data: $0, encoding: .utf8) } ?? "{\"kind\":\"\(kind)\"}"
    }

    private func metadataKind(_ raw: String) -> String {
        guard let data = raw.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let kind = object["kind"] as? String else { return "" }
        return kind
    }

    private func mergedMetadataJSON(existing: String?, adding: [String: String]) -> String {
        var dict: [String: String] = [:]
        if let existing, let data = existing.data(using: .utf8),
           let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            for (key, value) in object {
                if let string = value as? String { dict[key] = string }
                else { dict[key] = String(describing: value) }
            }
        }
        for (key, value) in adding { dict[key] = value }
        let data = try? JSONSerialization.data(withJSONObject: dict, options: [.sortedKeys])
        return data.flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
    }

    /// 当前历史 revision（按 session 或全局）；旧库没有记录时按已有条目数初始化，保持稳定。
    public func historyRevision(sessionID: String? = nil) -> Int64 {
        let key = (sessionID?.isEmpty == false) ? sessionID! : Self.globalHistoryRevisionKey
        var stored: Int64 = 0
        var found = false
        try? query("SELECT revision FROM history_revisions WHERE session_id = ? LIMIT 1", [key]) { stmt in
            found = true
            stored = sqlite3_column_int64(stmt, 0)
        }
        if found { return stored }
        let count = Int64(historyEntryCount(sessionID: sessionID))
        // 无条目时不写回修订号：避免清空历史后历史窗 reload()/historyPage 又插回一行。
        guard count > 0 else { return 0 }
        let initial = max(1, count)
        _ = try? run("INSERT OR IGNORE INTO history_revisions (session_id, revision, updated_at) VALUES (?, ?, ?)", [key, initial, Date().timeIntervalSince1970])
        return initial
    }

    private func bumpHistoryRevision(sessionID: String, now: Double) throws {
        for key in [sessionID, Self.globalHistoryRevisionKey] {
            let current = historyRevision(sessionID: key == Self.globalHistoryRevisionKey ? nil : key)
            try run("""
            INSERT INTO history_revisions (session_id, revision, updated_at) VALUES (?, ?, ?)
            ON CONFLICT(session_id) DO UPDATE SET revision=excluded.revision, updated_at=excluded.updated_at
            """, [key, current + 1, now])
        }
    }

    @discardableResult
    public func appendHistoryEntry(
        sessionID: String,
        role: String,
        kind: String,
        text: String,
        metadata: [String: String] = [:],
        createdAt: Date? = nil,
        id: String? = nil
    ) throws -> SQLiteHistoryEntry {
        let normalizedSession = sessionID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "local-default" : sessionID
        let entryID = id ?? "hist-\(UUID().uuidString)"
        let now = (createdAt ?? Date()).timeIntervalSince1970
        let cleanedText = String(text.replacingOccurrences(of: "\r\n", with: "\n").prefix(8000))
        let metadataString = metadataJSONString(kind: kind, metadata: metadata)
        let entry = SQLiteHistoryEntry(
            id: entryID,
            sessionID: normalizedSession,
            role: role,
            kind: kind,
            text: cleanedText,
            createdAt: now,
            metadata: metadataString
        )
        try exec("BEGIN IMMEDIATE")
        do {
            let sessionMeta = "{\"local_equivalent\":true,\"source\":\"runtime\"}"
            try run("INSERT OR IGNORE INTO history_sessions (id, title, created_at, updated_at, metadata) VALUES (?, ?, ?, ?, ?)", [normalizedSession, String(cleanedText.prefix(80)), now, now, sessionMeta])
            try run("UPDATE history_sessions SET updated_at = ? WHERE id = ?", [now, normalizedSession])
            try run("INSERT OR IGNORE INTO history_session (id, title, created_at, updated_at, payload) VALUES (?, ?, ?, ?, ?)", [normalizedSession, String(cleanedText.prefix(80)), now, now, "{\"local_equivalent\":true}"])
            try run("UPDATE history_session SET updated_at = ? WHERE id = ?", [now, normalizedSession])
            let changed = try run("INSERT OR IGNORE INTO history_entries (id, session_id, role, text, created_at, metadata) VALUES (?, ?, ?, ?, ?, ?)", [entryID, normalizedSession, role, cleanedText, now, metadataString])
            try run("INSERT OR IGNORE INTO history_items (id, session_id, role, kind, text, created_at, updated_at, payload) VALUES (?, ?, ?, ?, ?, ?, ?, ?)", [entryID, normalizedSession, role, kind, cleanedText, now, now, "{\"local_equivalent\":true}"])
            if changed > 0 {
                try bumpHistoryRevision(sessionID: normalizedSession, now: now)
            }
            try exec("COMMIT")
        } catch {
            _ = try? exec("ROLLBACK")
            throw error
        }
        return entry
    }

    public func upsertHistorySession(
        id: String,
        title: String = "",
        metadata: [String: String] = [:],
        createdAt: Date? = nil,
        updatedAt: Date? = nil
    ) throws {
        let sessionID = id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "local-default" : id
        let created = (createdAt ?? Date()).timeIntervalSince1970
        let updated = (updatedAt ?? createdAt ?? Date()).timeIntervalSince1970
        var existingMeta: String?
        try query("SELECT metadata FROM history_sessions WHERE id = ? LIMIT 1", [sessionID]) { stmt in
            existingMeta = text(stmt, 0)
        }
        var merged = mergedMetadataJSON(existing: existingMeta, adding: metadata)
        if existingMeta == nil {
            merged = mergedMetadataJSON(existing: merged, adding: ["local_equivalent": "true", "source": "runtime"])
        }
        try exec("BEGIN IMMEDIATE")
        do {
            if existingMeta == nil {
                try run("INSERT OR REPLACE INTO history_sessions (id, title, created_at, updated_at, metadata) VALUES (?, ?, ?, ?, ?)", [sessionID, title, created, updated, merged])
                try run("INSERT OR REPLACE INTO history_session (id, title, created_at, updated_at, payload) VALUES (?, ?, ?, ?, ?)", [sessionID, title, created, updated, "{\"local_equivalent\":true}"])
            } else {
                try run("UPDATE history_sessions SET title = CASE WHEN ? <> '' THEN ? ELSE title END, updated_at = ?, metadata = ? WHERE id = ?", [title, title, updated, merged, sessionID])
                let changed = try run("UPDATE history_session SET title = CASE WHEN ? <> '' THEN ? ELSE title END, updated_at = ?, payload = ? WHERE id = ?", [title, title, updated, "{\"local_equivalent\":true}", sessionID])
                if changed == 0 {
                    try run("INSERT OR IGNORE INTO history_session (id, title, created_at, updated_at, payload) VALUES (?, ?, ?, ?, ?)", [sessionID, title, created, updated, "{\"local_equivalent\":true}"])
                }
            }
            try exec("COMMIT")
        } catch {
            _ = try? exec("ROLLBACK")
            throw error
        }
    }

    /// 关联历史 session 与本地 task/checkpoint；不改变 checkpoint JSON 主流程。
    public func bindHistorySession(sessionID: String, taskID: UUID?, checkpointID: String?, status: String? = nil) throws {
        let now = Date().timeIntervalSince1970
        var adding: [String: String] = ["local_equivalent": "true", "source": "runtime"]
        if let taskID { adding["task_id"] = taskID.uuidString }
        if let checkpointID { adding["checkpoint_id"] = checkpointID }
        if let status, !status.isEmpty { adding["status"] = status }
        try upsertHistorySession(id: sessionID, metadata: adding, updatedAt: Date(timeIntervalSince1970: now))
        if let taskID {
            let taskKey = taskID.uuidString
            try run("INSERT OR REPLACE INTO task_meta (task_id, key, value, updated_at) VALUES (?, ?, ?, ?)", [taskKey, "history_session_id", sessionID, now])
            if let checkpointID, !checkpointID.isEmpty {
                try run("INSERT OR REPLACE INTO task_meta (task_id, key, value, updated_at) VALUES (?, ?, ?, ?)", [taskKey, "checkpoint_id", checkpointID, now])
            }
        }
        if let checkpointID, !checkpointID.isEmpty {
            let replyID = taskID?.uuidString ?? sessionID
            try run("""
            INSERT INTO history_reply_state (session_id, reply_id, status, updated_at) VALUES (?, ?, ?, ?)
            ON CONFLICT(session_id) DO UPDATE SET reply_id=excluded.reply_id, status=excluded.status, updated_at=excluded.updated_at
            """, [sessionID, replyID, status ?? "active", now])
        }
    }

    public func historySessionID(forTaskID taskID: UUID) -> String? {
        let key = taskID.uuidString
        var value: String?
        try? query("SELECT value FROM task_meta WHERE task_id = ? AND key = 'history_session_id' LIMIT 1", [key]) { stmt in
            value = text(stmt, 0)
        }
        if let value, !value.isEmpty { return value }
        try? query("SELECT id FROM history_sessions WHERE metadata LIKE ? ORDER BY updated_at DESC LIMIT 1", ["%\"task_id\":\"\(key)\"%"]) { stmt in
            value = text(stmt, 0)
        }
        return value
    }

    public func historySessionID(forCheckpointID checkpointID: String) -> String? {
        let direct = "checkpoint:\(checkpointID)"
        var exists = false
        try? query("SELECT 1 FROM history_sessions WHERE id = ? LIMIT 1", [direct]) { stmt in
            _ = stmt
            exists = true
        }
        if exists { return direct }
        var value: String?
        try? query("SELECT id FROM history_sessions WHERE metadata LIKE ? ORDER BY updated_at DESC LIMIT 1", ["%\"checkpoint_id\":\"\(checkpointID)\"%"]) { stmt in
            value = text(stmt, 0)
        }
        return value
    }

    public func historySessions(limit: Int = 200) -> [[String: String]] {
        var rows: [[String: String]] = []
        try? query("SELECT id, title, created_at, updated_at, metadata FROM history_sessions ORDER BY updated_at DESC LIMIT ?", [max(0, limit)]) { stmt in
            rows.append([
                "id": text(stmt, 0) ?? "",
                "title": text(stmt, 1) ?? "",
                "created_at": String(sqlite3_column_double(stmt, 2)),
                "updated_at": String(sqlite3_column_double(stmt, 3)),
                "metadata": text(stmt, 4) ?? ""
            ])
        }
        return rows
    }

    /// 按 session 分页读取本地历史（created_at DESC, id DESC）；返回对齐后的 offset、hasMore/nextPage/revision。
    public func historyPage(sessionID: String? = nil, limit: Int = 50, offset: Int = 0) -> SQLiteHistoryPage {
        let normalizedSession = sessionID?.trimmingCharacters(in: .whitespacesAndNewlines)
        let filterSession = (normalizedSession?.isEmpty == false) ? normalizedSession : nil
        let pageLimit = max(1, min(500, limit))
        let rawOffset = max(0, offset)
        let pageOffset = (rawOffset / pageLimit) * pageLimit
        var total = 0
        if let filterSession {
            try? query("SELECT COUNT(*) FROM history_entries WHERE session_id = ?", [filterSession]) { stmt in total = Int(sqlite3_column_int64(stmt, 0)) }
        } else {
            try? query("SELECT COUNT(*) FROM history_entries") { stmt in total = Int(sqlite3_column_int64(stmt, 0)) }
        }
        var entries: [SQLiteHistoryEntry] = []
        let sql = filterSession == nil
            ? "SELECT id, session_id, role, text, created_at, metadata FROM history_entries ORDER BY created_at DESC, id DESC LIMIT ? OFFSET ?"
            : "SELECT id, session_id, role, text, created_at, metadata FROM history_entries WHERE session_id = ? ORDER BY created_at DESC, id DESC LIMIT ? OFFSET ?"
        let values: [Any?] = filterSession == nil ? [pageLimit, pageOffset] : [filterSession, pageLimit, pageOffset]
        try? query(sql, values) { stmt in
            let metadata = text(stmt, 5) ?? "{}"
            entries.append(SQLiteHistoryEntry(
                id: text(stmt, 0) ?? "",
                sessionID: text(stmt, 1) ?? "",
                role: text(stmt, 2) ?? "",
                kind: metadataKind(metadata),
                text: text(stmt, 3) ?? "",
                createdAt: sqlite3_column_double(stmt, 4),
                metadata: metadata
            ))
        }
        let hasMore = pageOffset + entries.count < total
        let nextPage: Int? = hasMore ? (pageOffset / pageLimit + 1) : nil
        let revision = historyRevision(sessionID: filterSession)
        return SQLiteHistoryPage(
            sessionID: filterSession,
            entries: entries,
            total: total,
            limit: pageLimit,
            offset: pageOffset,
            hasMore: hasMore,
            nextPage: nextPage,
            revision: revision
        )
    }

    /// 按 id 读取单条历史（含 role/kind/text/createdAt/metadata）；无匹配返回 nil。
    public func historyEntry(id: String) -> SQLiteHistoryEntry? {
        var entry: SQLiteHistoryEntry?
        try? query("SELECT id, session_id, role, text, created_at, metadata FROM history_entries WHERE id = ? LIMIT 1", [id]) { stmt in
            let metadata = text(stmt, 5) ?? "{}"
            entry = SQLiteHistoryEntry(
                id: text(stmt, 0) ?? "",
                sessionID: text(stmt, 1) ?? "",
                role: text(stmt, 2) ?? "",
                kind: metadataKind(metadata),
                text: text(stmt, 3) ?? "",
                createdAt: sqlite3_column_double(stmt, 4),
                metadata: metadata
            )
        }
        return entry
    }

    /// 删除单条历史（同事务清理 entries/items/chunks/file_item_refs）；不存在返回 0。
    public func deleteHistoryEntry(id: String) throws -> Int {
        try exec("BEGIN IMMEDIATE")
        do {
            let deleted = try run("DELETE FROM history_entries WHERE id = ?", [id])
            _ = try run("DELETE FROM history_items WHERE id = ?", [id])
            _ = try run("DELETE FROM history_assistant_chunks WHERE entry_id = ?", [id])
            _ = try run("DELETE FROM file_item_refs WHERE item_id = ?", [id])
            try exec("COMMIT")
            return deleted
        } catch {
            _ = try? exec("ROLLBACK")
            throw error
        }
    }

    /// 删除整个 session 的历史（不删 history_blobs）；返回删除的 history_entries 行数，不存在返回 0。
    public func deleteHistorySession(sessionID: String) throws -> Int {
        let normalized = sessionID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else { return 0 }
        var entryIDs: [String] = []
        try query("SELECT id FROM history_entries WHERE session_id = ?", [normalized]) { stmt in
            if let value = text(stmt, 0) { entryIDs.append(value) }
        }
        var itemIDs: [String] = []
        try query("SELECT id FROM history_items WHERE session_id = ?", [normalized]) { stmt in
            if let value = text(stmt, 0) { itemIDs.append(value) }
        }
        var sessionExists = false
        try query("SELECT 1 FROM history_sessions WHERE id = ? UNION SELECT 1 FROM history_session WHERE id = ? LIMIT 1", [normalized, normalized]) { _ in
            sessionExists = true
        }
        guard !entryIDs.isEmpty || !itemIDs.isEmpty || sessionExists else { return 0 }
        let relatedItemIDs = Array(Set(itemIDs).union(entryIDs))
        try exec("BEGIN IMMEDIATE")
        do {
            for itemID in relatedItemIDs {
                _ = try run("DELETE FROM file_item_refs WHERE item_id = ?", [itemID])
            }
            for entryID in entryIDs {
                _ = try run("DELETE FROM history_assistant_chunks WHERE entry_id = ?", [entryID])
            }
            _ = try run("DELETE FROM history_assistant_chunks WHERE session_id = ?", [normalized])
            _ = try run("DELETE FROM history_message_chunks WHERE session_id = ?", [normalized])
            let deleted = try run("DELETE FROM history_entries WHERE session_id = ?", [normalized])
            _ = try run("DELETE FROM history_items WHERE session_id = ?", [normalized])
            _ = try run("DELETE FROM history_reply_state WHERE session_id = ?", [normalized])
            _ = try run("DELETE FROM history_revisions WHERE session_id = ?", [normalized])
            _ = try run("DELETE FROM history_sessions WHERE id = ?", [normalized])
            _ = try run("DELETE FROM history_session WHERE id = ?", [normalized])
            try exec("COMMIT")
            return deleted
        } catch {
            _ = try? exec("ROLLBACK")
            throw error
        }
    }

    /// 单事务清空 10 张历史相关表（不动 tasks/note_files/local_audit/tool_events/migration_log）；返回删除行数合计。
    public func clearHistory(failAfterTables: Int? = nil) throws -> Int {
        let tables = [
            "history_entries", "history_items", "history_sessions", "history_session",
            "history_reply_state", "history_assistant_chunks", "history_message_chunks",
            "history_revisions", "history_blobs", "file_item_refs"
        ]
        try exec("BEGIN IMMEDIATE")
        do {
            var total = 0
            var index = 0
            for table in tables {
                total += try run("DELETE FROM \(table)")
                index += 1
                if let failAfterTables, index > failAfterTables {
                    throw SQLiteLocalStoreError.injectedFailure("clearHistory 达到测试注入上限 \(failAfterTables)")
                }
            }
            try exec("COMMIT")
            return total
        } catch {
            _ = try? exec("ROLLBACK")
            throw error
        }
    }

    /// 兼容旧调用：返回按时间倒序前 N 条字典行，字段与旧版一致。
    public func localHistoryEntries(limit: Int = 200) -> [[String: String]] {
        let page = historyPage(sessionID: nil, limit: limit, offset: 0)
        return page.entries.map { entry in
            [
                "id": entry.id,
                "session_id": entry.sessionID,
                "role": entry.role,
                "text": entry.text,
                "metadata": entry.metadata
            ]
        }
    }

    /// 最近历史的安全摘录（用于本地 prompt 注入），总长受 maxChars 限制。
    public func historyContextText(sessionID: String? = nil, limit: Int = 8, maxChars: Int = 1200) -> String {
        let budget = max(0, maxChars)
        guard budget > 0, limit > 0 else { return "" }
        let filterSession = sessionID?.trimmingCharacters(in: .whitespacesAndNewlines)
        let useSession = filterSession?.isEmpty == false
        var rows: [SQLiteHistoryEntry] = []
        let sql = useSession
            ? "SELECT id, session_id, role, text, created_at, metadata FROM history_entries WHERE session_id = ? ORDER BY created_at DESC, id DESC LIMIT ?"
            : "SELECT id, session_id, role, text, created_at, metadata FROM history_entries ORDER BY created_at DESC, id DESC LIMIT ?"
        let values: [Any?] = useSession ? [filterSession!, max(1, min(100, limit))] : [max(1, min(100, limit))]
        try? query(sql, values) { stmt in
            let metadata = text(stmt, 5) ?? "{}"
            rows.append(SQLiteHistoryEntry(
                id: text(stmt, 0) ?? "",
                sessionID: text(stmt, 1) ?? "",
                role: text(stmt, 2) ?? "",
                kind: metadataKind(metadata),
                text: text(stmt, 3) ?? "",
                createdAt: sqlite3_column_double(stmt, 4),
                metadata: metadata
            ))
        }
        var lines: [String] = []
        var used = 0
        for entry in rows {
            let single = entry.text
                .replacingOccurrences(of: "\r\n", with: " ")
                .replacingOccurrences(of: "\n", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !single.isEmpty else { continue }
            let label = entry.kind.isEmpty ? entry.role : "\(entry.role)/\(entry.kind)"
            var line = "[\(label)] \(String(single.prefix(220)))"
            let separatorCost = lines.isEmpty ? 0 : 1
            if used + separatorCost >= budget { break }
            let remaining = budget - used - separatorCost
            if line.count > remaining { line = String(line.prefix(max(0, remaining))) }
            guard !line.isEmpty else { break }
            lines.append(line)
            used += line.count + separatorCost
        }
        return lines.reversed().joined(separator: "\n")
    }

    // MARK: - 本地记忆同步（memoryUpdate / memoryUpdateChunk 本地等价，不接官方云端同步）

    public func memoryValue(forKey key: String) -> String? {
        var value: String?
        try? query("SELECT value FROM memory_state WHERE key = ? LIMIT 1", [key]) { stmt in
            value = text(stmt, 0)
        }
        return value
    }

    public func setMemoryValue(_ value: String, forKey key: String) throws {
        let now = Date().timeIntervalSince1970
        try run("""
        INSERT INTO memory_state (key, value, updated_at) VALUES (?, ?, ?)
        ON CONFLICT(key) DO UPDATE SET value=excluded.value, updated_at=excluded.updated_at
        """, [key, value, now])
    }

    public func memoryRevision() -> Int64 {
        Int64(memoryValue(forKey: "revision") ?? "0") ?? 0
    }

    public func memoryTaskRecords(limit: Int = 200) -> [SQLiteMemoryTask] {
        var rows: [SQLiteMemoryTask] = []
        try? query("SELECT id, title, prompt, status, payload, updated_at FROM memory_tasks ORDER BY updated_at DESC, id ASC LIMIT ?", [max(0, limit)]) { stmt in
            rows.append(SQLiteMemoryTask(
                id: text(stmt, 0) ?? "",
                title: text(stmt, 1) ?? "",
                prompt: text(stmt, 2) ?? "",
                status: text(stmt, 3) ?? "",
                payload: text(stmt, 4) ?? "",
                updatedAt: sqlite3_column_double(stmt, 5)
            ))
        }
        return rows
    }

    public func memorySnapshot(limit: Int = 200) -> SQLiteMemorySnapshot {
        var values: [String: String] = [:]
        try? query("SELECT key, value FROM memory_state") { stmt in
            if let key = text(stmt, 0), let value = text(stmt, 1) { values[key] = value }
        }
        let revision = Int64(values["revision"] ?? "0") ?? 0
        let nextTaskID = values["next_task_id"].flatMap { Int64($0) }
        return SQLiteMemorySnapshot(
            revision: revision,
            lastUpdateID: values["last_update_id"],
            nextTaskID: nextTaskID,
            keyValues: values,
            tasks: memoryTaskRecords(limit: limit)
        )
    }

    public func memoryUpdateRecord(updateID: String) -> [String: String]? {
        var row: [String: String]?
        try? query("SELECT update_id, base_revision, origin_event_id, result, error, raw, chunked, chunk_count, revision_after FROM memory_updates WHERE update_id = ? LIMIT 1", [updateID]) { stmt in
            row = [
                "update_id": text(stmt, 0) ?? "",
                "base_revision": text(stmt, 1) ?? "",
                "origin_event_id": text(stmt, 2) ?? "",
                "result": text(stmt, 3) ?? "",
                "error": text(stmt, 4) ?? "",
                "raw": text(stmt, 5) ?? "",
                "chunked": String(sqlite3_column_int64(stmt, 6)),
                "chunk_count": String(sqlite3_column_int64(stmt, 7)),
                "revision_after": text(stmt, 8) ?? ""
            ]
        }
        return row
    }

    public func memoryUpdateRecords(limit: Int = 200) -> [[String: String]] {
        var rows: [[String: String]] = []
        try? query("SELECT update_id, base_revision, origin_event_id, result, error, raw, chunked, chunk_count, revision_after, updated_at FROM memory_updates ORDER BY updated_at DESC LIMIT ?", [max(0, limit)]) { stmt in
            rows.append([
                "update_id": text(stmt, 0) ?? "",
                "base_revision": text(stmt, 1) ?? "",
                "origin_event_id": text(stmt, 2) ?? "",
                "result": text(stmt, 3) ?? "",
                "error": text(stmt, 4) ?? "",
                "raw": text(stmt, 5) ?? "",
                "chunked": String(sqlite3_column_int64(stmt, 6)),
                "chunk_count": String(sqlite3_column_int64(stmt, 7)),
                "revision_after": text(stmt, 8) ?? "",
                "updated_at": String(sqlite3_column_double(stmt, 9))
            ])
        }
        return rows
    }

    public func memoryUpdateChunkCount(updateID: String) -> Int {
        var count = 0
        try? query("SELECT COUNT(*) FROM memory_update_chunks WHERE update_id = ?", [updateID]) { stmt in count = Int(sqlite3_column_int64(stmt, 0)) }
        return count
    }

    private func jsonStringValue(_ value: OfficialJSONValue?) -> String {
        guard let value else { return "{}" }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(value), let string = String(data: data, encoding: .utf8) else { return "{}" }
        return string
    }

    private func recordMemoryUpdateAudit(updateID: String, baseRevision: Int64?, originEventID: String?, result: String, error: String?, raw: String, chunked: Bool, chunkCount: Int, revisionAfter: Int64) {
        let now = Date().timeIntervalSince1970
        _ = try? run("""
        INSERT INTO memory_updates (update_id, base_revision, origin_event_id, result, error, raw, chunked, chunk_count, revision_after, created_at, updated_at)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT(update_id) DO UPDATE SET base_revision=excluded.base_revision, origin_event_id=excluded.origin_event_id,
            result=excluded.result, error=excluded.error, raw=excluded.raw, chunked=excluded.chunked,
            chunk_count=excluded.chunk_count, revision_after=excluded.revision_after, updated_at=excluded.updated_at
        """, [updateID, baseRevision, originEventID, result, error, raw, chunked, chunkCount, revisionAfter, now, now])
    }

    private func logMemoryAudit(_ message: String) {
        let now = Date().timeIntervalSince1970
        _ = try? run("INSERT OR IGNORE INTO local_audit (id, kind, message, created_at) VALUES (?, ?, ?, ?)", [UUID().uuidString, "memory.update", message, now])
    }

    private func parseMutationRaw(_ raw: OfficialJSONValue?) -> (raw: OfficialJSONValue?, rawString: String, object: [String: OfficialJSONValue]) {
        var normalized = raw
        var rawString = "{}"
        if let raw {
            if case .string(let string) = raw,
               let data = string.data(using: .utf8),
               let parsed = try? JSONDecoder().decode(OfficialJSONValue.self, from: data) {
                normalized = parsed
                rawString = string
            } else {
                rawString = jsonStringValue(raw)
            }
        }
        var object: [String: OfficialJSONValue] = [:]
        if case .object(let dict)? = normalized { object = dict }
        return (normalized, rawString, object)
    }

    private func objectValue(_ object: [String: OfficialJSONValue], keys: String...) -> OfficialJSONValue? {
        for key in keys {
            if let value = object[key] { return value }
        }
        let lowered = Set(keys.map { $0.lowercased() })
        for (key, value) in object where lowered.contains(key.lowercased()) {
            return value
        }
        return nil
    }

    private func parsedMemoryIDStrings(_ value: OfficialJSONValue?) -> [String] {
        guard let value else { return [] }
        switch value {
        case .string(let string): return string.isEmpty ? [] : [string]
        case .number(let number): return [number == number.rounded() ? String(Int64(number)) : String(number)]
        case .array(let items):
            return items.flatMap { parsedMemoryIDStrings($0) }
        case .object(let dict):
            // 若对象本身带 id/taskID，当作单条；否则按 map key 当 id。
            if let id = objectValue(dict, keys: "id", "taskID", "task_id")?.stringValue { return [id] }
            return Array(dict.keys).sorted()
        default: return []
        }
    }

    private func parseUpsertTasks(_ value: OfficialJSONValue?) -> [SQLiteMemoryTask] {
        guard let value else { return [] }
        let now = Date().timeIntervalSince1970
        func taskFromObject(_ object: [String: OfficialJSONValue], fallbackID: String?) -> SQLiteMemoryTask? {
            let id = objectValue(object, keys: "id", "taskID", "task_id")?.stringValue ?? fallbackID
            guard let id, !id.isEmpty else { return nil }
            let title = objectValue(object, keys: "title", "name")?.stringValue ?? objectValue(object, keys: "prompt")?.stringValue ?? ""
            let prompt = objectValue(object, keys: "prompt", "title")?.stringValue ?? title
            let status = objectValue(object, keys: "status", "state")?.stringValue ?? ""
            return SQLiteMemoryTask(id: id, title: title, prompt: prompt, status: status, payload: jsonStringValue(.object(object)), updatedAt: now)
        }
        switch value {
        case .array(let items):
            return items.compactMap { item in
                switch item {
                case .object(let object):
                    return taskFromObject(object, fallbackID: nil)
                case .string, .number:
                    let stringID = item.stringValue ?? ""
                    guard !stringID.isEmpty else { return nil }
                    return SQLiteMemoryTask(id: stringID, title: "", prompt: "", status: "", payload: jsonStringValue(item), updatedAt: now)
                default:
                    return nil
                }
            }
        case .object(let object):
            if let single = taskFromObject(object, fallbackID: nil) {
                if objectValue(object, keys: "id", "taskID", "task_id") != nil {
                    return [single]
                }
            }
            return object.keys.sorted().compactMap { key in
                let value = object[key]!
                if case .object(let nested) = value {
                    return taskFromObject(nested, fallbackID: key)
                }
                return SQLiteMemoryTask(id: key, title: value.stringValue ?? "", prompt: "", status: "", payload: jsonStringValue(value), updatedAt: now)
            }
        case .string(let id):
            return id.isEmpty ? [] : [SQLiteMemoryTask(id: id, title: "", prompt: "", status: "", payload: jsonStringValue(.string(id)), updatedAt: now)]
        default:
            return []
        }
    }

    private func processMemoryMutation(
        updateID: String?,
        baseRevision: Int64?,
        originEventID: String?,
        nextTaskID: Int64?,
        raw: OfficialJSONValue?,
        chunked: Bool = false,
        chunkCount: Int = 0
    ) -> MemoryUpdateResult {
        let parsed = parseMutationRaw(raw)
        let rawObject = parsed.object
        let resolvedUpdateID = updateID ?? objectValue(rawObject, keys: "updateID", "update_id", "id")?.stringValue
        let resolvedBase = baseRevision ?? objectValue(rawObject, keys: "baseRevision", "base_revision")?.int64Value
        let resolvedOrigin = originEventID ?? objectValue(rawObject, keys: "originEventID", "origin_event_id")?.stringValue
        let resolvedNextTaskID = nextTaskID ?? objectValue(rawObject, keys: "nextTaskID", "next_task_id")?.int64Value
        let currentRevision = memoryRevision()
        guard let resolvedUpdateID, !resolvedUpdateID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            logMemoryAudit("memory.update invalid：缺少 updateID，未应用")
            return MemoryUpdateResult(updateID: nil, status: MemoryUpdateResult.statusInvalid, revision: currentRevision, message: "缺少 updateID，拒绝应用", chunkCount: chunkCount)
        }
        if let existing = memoryUpdateRecord(updateID: resolvedUpdateID) {
            let existingResult = existing["result"] ?? ""
            if existingResult != MemoryUpdateResult.statusBuffered && !existingResult.isEmpty {
                logMemoryAudit("memory.update duplicate：updateID=\(resolvedUpdateID) 原结果=\(existingResult)，幂等忽略")
                return MemoryUpdateResult(updateID: resolvedUpdateID, status: MemoryUpdateResult.statusDuplicate, revision: currentRevision, message: "重复 updateID（原结果 \(existingResult)），幂等忽略", chunkCount: chunkCount)
            }
        }
        // 冲突检测在事务外先给出可审计结果；真正应用仍在事务内复核 revision。
        if let resolvedBase, resolvedBase != currentRevision {
            let status = resolvedBase < currentRevision ? MemoryUpdateResult.statusStale : MemoryUpdateResult.statusConflict
            let message: String
            if resolvedBase < currentRevision {
                message = "baseRevision=\(resolvedBase) 小于本地 revision=\(currentRevision)，过期更新不覆盖"
            } else {
                message = "baseRevision=\(resolvedBase) 大于本地 revision=\(currentRevision)，冲突更新不覆盖"
            }
            recordMemoryUpdateAudit(updateID: resolvedUpdateID, baseRevision: resolvedBase, originEventID: resolvedOrigin, result: status, error: message, raw: parsed.rawString, chunked: chunked, chunkCount: chunkCount, revisionAfter: currentRevision)
            logMemoryAudit("memory.update \(status)：updateID=\(resolvedUpdateID) \(message)")
            return MemoryUpdateResult(updateID: resolvedUpdateID, status: status, revision: currentRevision, message: message, chunkCount: chunkCount)
        }

        let upsertValue = objectValue(rawObject, keys: "upsertTasks", "upsert_tasks", "tasks")
        let deleteValue = objectValue(rawObject, keys: "deleteTaskIDs", "delete_task_ids", "deleteTaskIds")
        var upsertTasks = parseUpsertTasks(upsertValue)
        var deleteIDs = parsedMemoryIDStrings(deleteValue)
        // 数组字段为空且其他字段也缺失时仍允许 nextTaskID-only 更新；完全空载荷记为 invalid。
        let hasContent = upsertValue != nil || deleteValue != nil || resolvedNextTaskID != nil
        if !hasContent {
            let message = "memory.update 载荷为空或不可识别，未应用"
            recordMemoryUpdateAudit(updateID: resolvedUpdateID, baseRevision: resolvedBase, originEventID: resolvedOrigin, result: MemoryUpdateResult.statusInvalid, error: message, raw: parsed.rawString, chunked: chunked, chunkCount: chunkCount, revisionAfter: currentRevision)
            logMemoryAudit("memory.update invalid：updateID=\(resolvedUpdateID) \(message)")
            return MemoryUpdateResult(updateID: resolvedUpdateID, status: MemoryUpdateResult.statusInvalid, revision: currentRevision, message: message, chunkCount: chunkCount)
        }
        // 过滤空 ID，并去重（同一 update 内重复 id 只写一次）。
        var seen = Set<String>()
        upsertTasks = upsertTasks.filter { !$0.id.isEmpty && seen.insert($0.id).inserted }
        deleteIDs = Array(Set(deleteIDs.filter { !$0.isEmpty }))
        let now = Date().timeIntervalSince1970
        var applied = 0
        var deleted = 0
        var finalRevision = currentRevision
        do {
            try exec("BEGIN IMMEDIATE")
            // 事务内复核 revision 与 updateID 幂等，避免并发双写。
            let txRevision = memoryRevision()
            if let existing = memoryUpdateRecord(updateID: resolvedUpdateID), !(existing["result"] ?? "").isEmpty, (existing["result"] ?? "") != MemoryUpdateResult.statusBuffered {
                try exec("COMMIT")
                return MemoryUpdateResult(updateID: resolvedUpdateID, status: MemoryUpdateResult.statusDuplicate, revision: txRevision, message: "重复 updateID（事务内复核），幂等忽略", chunkCount: chunkCount)
            }
            if let resolvedBase, resolvedBase != txRevision {
                let status = resolvedBase < txRevision ? MemoryUpdateResult.statusStale : MemoryUpdateResult.statusConflict
                let message = resolvedBase < txRevision
                    ? "baseRevision=\(resolvedBase) 小于本地 revision=\(txRevision)，过期更新不覆盖"
                    : "baseRevision=\(resolvedBase) 大于本地 revision=\(txRevision)，冲突更新不覆盖"
                recordMemoryUpdateAudit(updateID: resolvedUpdateID, baseRevision: resolvedBase, originEventID: resolvedOrigin, result: status, error: message, raw: parsed.rawString, chunked: chunked, chunkCount: chunkCount, revisionAfter: txRevision)
                try exec("COMMIT")
                return MemoryUpdateResult(updateID: resolvedUpdateID, status: status, revision: txRevision, message: message, chunkCount: chunkCount)
            }
            for task in upsertTasks {
                try run("""
                INSERT INTO memory_tasks (id, title, prompt, status, payload, updated_at) VALUES (?, ?, ?, ?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET
                    title = CASE WHEN excluded.title <> '' THEN excluded.title ELSE memory_tasks.title END,
                    prompt = CASE WHEN excluded.prompt <> '' THEN excluded.prompt ELSE memory_tasks.prompt END,
                    status = CASE WHEN excluded.status <> '' THEN excluded.status ELSE memory_tasks.status END,
                    payload = excluded.payload,
                    updated_at = excluded.updated_at
                """, [task.id, task.title, task.prompt, task.status, task.payload, now])
                applied += 1
            }
            for id in deleteIDs {
                deleted += try run("DELETE FROM memory_tasks WHERE id = ?", [id])
            }
            finalRevision = txRevision + 1
            try run("""
            INSERT INTO memory_state (key, value, updated_at) VALUES (?, ?, ?)
            ON CONFLICT(key) DO UPDATE SET value=excluded.value, updated_at=excluded.updated_at
            """, ["revision", String(finalRevision), now])
            try run("""
            INSERT INTO memory_state (key, value, updated_at) VALUES (?, ?, ?)
            ON CONFLICT(key) DO UPDATE SET value=excluded.value, updated_at=excluded.updated_at
            """, ["last_update_id", resolvedUpdateID, now])
            if let resolvedNextTaskID {
                try run("""
                INSERT INTO memory_state (key, value, updated_at) VALUES (?, ?, ?)
                ON CONFLICT(key) DO UPDATE SET value=excluded.value, updated_at=excluded.updated_at
                """, ["next_task_id", String(resolvedNextTaskID), now])
            }
            recordMemoryUpdateAudit(updateID: resolvedUpdateID, baseRevision: resolvedBase, originEventID: resolvedOrigin, result: MemoryUpdateResult.statusApplied, error: nil, raw: parsed.rawString, chunked: chunked, chunkCount: chunkCount, revisionAfter: finalRevision)
            try run("INSERT OR IGNORE INTO local_audit (id, kind, message, created_at) VALUES (?, ?, ?, ?)", [UUID().uuidString, "memory.update", "memory.update applied：updateID=\(resolvedUpdateID) revision=\(txRevision)->\(finalRevision) upsert=\(applied) delete=\(deleted) chunked=\(chunked)", now])
            try exec("COMMIT")
        } catch {
            _ = try? exec("ROLLBACK")
            let message = "memory.update 应用失败已回滚：\(error.localizedDescription)"
            recordMemoryUpdateAudit(updateID: resolvedUpdateID, baseRevision: resolvedBase, originEventID: resolvedOrigin, result: MemoryUpdateResult.statusInvalid, error: message, raw: parsed.rawString, chunked: chunked, chunkCount: chunkCount, revisionAfter: currentRevision)
            logMemoryAudit(message)
            return MemoryUpdateResult(updateID: resolvedUpdateID, status: MemoryUpdateResult.statusInvalid, revision: currentRevision, message: message, chunkCount: chunkCount)
        }
        return MemoryUpdateResult(updateID: resolvedUpdateID, status: MemoryUpdateResult.statusApplied, revision: finalRevision, message: "已应用本地记忆更新", appliedTaskCount: applied, deletedTaskCount: deleted, chunkCount: chunkCount, nextTaskID: resolvedNextTaskID)
    }

    public func ingestMemoryUpdate(_ mutation: OfficialTaskStateMutation) -> MemoryUpdateResult {
        processMemoryMutation(
            updateID: mutation.updateID,
            baseRevision: mutation.baseRevision,
            originEventID: mutation.originEventID,
            nextTaskID: mutation.nextTaskID,
            raw: mutation.raw
        )
    }

    public func ingestMemoryUpdateChunk(_ chunk: OfficialTaskStateMutationChunk) -> MemoryUpdateResult {
        let currentRevision = memoryRevision()
        guard let updateID = chunk.updateID?.trimmingCharacters(in: .whitespacesAndNewlines), !updateID.isEmpty else {
            logMemoryAudit("memory.update.chunk invalid：缺少 updateID，未缓冲")
            return MemoryUpdateResult(updateID: nil, status: MemoryUpdateResult.statusInvalid, revision: currentRevision, message: "缺少 updateID，拒绝缓冲分块")
        }
        if let existing = memoryUpdateRecord(updateID: updateID) {
            let existingResult = existing["result"] ?? ""
            if existingResult != MemoryUpdateResult.statusBuffered && !existingResult.isEmpty {
                logMemoryAudit("memory.update.chunk duplicate：updateID=\(updateID) 原结果=\(existingResult)，幂等忽略")
                return MemoryUpdateResult(updateID: updateID, status: MemoryUpdateResult.statusDuplicate, revision: currentRevision, message: "重复 updateID（原结果 \(existingResult)），幂等忽略", chunkCount: memoryUpdateChunkCount(updateID: updateID))
            }
        }
        let chunkText: String
        if let rawChunk = chunk.chunk {
            chunkText = rawChunk
        } else if let raw = chunk.raw {
            if case .string(let string) = raw { chunkText = string }
            else { chunkText = jsonStringValue(raw) }
        } else {
            chunkText = ""
        }
        guard !chunkText.isEmpty else {
            let message = "chunk 为空，拒绝缓冲"
            recordMemoryUpdateAudit(updateID: updateID, baseRevision: nil, originEventID: nil, result: MemoryUpdateResult.statusInvalid, error: message, raw: "", chunked: true, chunkCount: 0, revisionAfter: currentRevision)
            logMemoryAudit("memory.update.chunk invalid：updateID=\(updateID) \(message)")
            return MemoryUpdateResult(updateID: updateID, status: MemoryUpdateResult.statusInvalid, revision: currentRevision, message: message)
        }
        let now = Date().timeIntervalSince1970
        var combined = ""
        var chunkCount = 0
        var duplicateChunk = false
        do {
            try exec("BEGIN IMMEDIATE")
            var existingRow = memoryUpdateRecord(updateID: updateID)
            if let existingRow, let existingResult = existingRow["result"], existingResult != MemoryUpdateResult.statusBuffered && !existingResult.isEmpty {
                try exec("COMMIT")
                return MemoryUpdateResult(updateID: updateID, status: MemoryUpdateResult.statusDuplicate, revision: currentRevision, message: "重复 updateID（原结果 \(existingResult)），幂等忽略", chunkCount: memoryUpdateChunkCount(updateID: updateID))
            }
            // 相同 chunk 重传视为幂等重复（仅忽略该块，不改顺序）。
            var sameChunkCount = 0
            try query("SELECT COUNT(*) FROM memory_update_chunks WHERE update_id = ? AND chunk = ?", [updateID, chunkText]) { stmt in
                sameChunkCount = Int(sqlite3_column_int64(stmt, 0))
            }
            if sameChunkCount > 0 {
                duplicateChunk = true
            } else {
                var nextIndex = 0
                try query("SELECT COALESCE(MAX(chunk_index) + 1, 0) FROM memory_update_chunks WHERE update_id = ?", [updateID]) { stmt in
                    nextIndex = Int(sqlite3_column_int64(stmt, 0))
                }
                try run("INSERT INTO memory_update_chunks (update_id, chunk_index, chunk, created_at) VALUES (?, ?, ?, ?)", [updateID, nextIndex, chunkText, now])
            }
            try query("SELECT chunk FROM memory_update_chunks WHERE update_id = ? ORDER BY chunk_index ASC", [updateID]) { stmt in
                combined += text(stmt, 0) ?? ""
                chunkCount += 1
            }
            if existingRow == nil {
                try run("INSERT OR IGNORE INTO memory_updates (update_id, base_revision, origin_event_id, result, error, raw, chunked, chunk_count, revision_after, created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)", [updateID, nil, nil, MemoryUpdateResult.statusBuffered, nil, combined, true, chunkCount, currentRevision, now, now])
                existingRow = memoryUpdateRecord(updateID: updateID)
            } else {
                try run("UPDATE memory_updates SET result = ?, error = NULL, raw = ?, chunked = 1, chunk_count = ?, updated_at = ? WHERE update_id = ?", [MemoryUpdateResult.statusBuffered, combined, chunkCount, now, updateID])
            }
            try exec("COMMIT")
        } catch {
            _ = try? exec("ROLLBACK")
            let message = "分块缓冲失败：\(error.localizedDescription)"
            logMemoryAudit("memory.update.chunk invalid：updateID=\(updateID) \(message)")
            return MemoryUpdateResult(updateID: updateID, status: MemoryUpdateResult.statusInvalid, revision: currentRevision, message: message)
        }

        let trimmed = combined.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = trimmed.first, (first == "{" || first == "[") else {
            let message = "分块合并后不是 JSON 对象，标记 invalid"
            recordMemoryUpdateAudit(updateID: updateID, baseRevision: nil, originEventID: nil, result: MemoryUpdateResult.statusInvalid, error: message, raw: combined, chunked: true, chunkCount: chunkCount, revisionAfter: currentRevision)
            logMemoryAudit("memory.update.chunk invalid：updateID=\(updateID) \(message)")
            return MemoryUpdateResult(updateID: updateID, status: MemoryUpdateResult.statusInvalid, revision: currentRevision, message: message, chunkCount: chunkCount)
        }
        let data = Data(trimmed.utf8)
        if let parsed = try? JSONDecoder().decode(OfficialJSONValue.self, from: data) {
            if case .object = parsed {
                let result = processMemoryMutation(updateID: updateID, baseRevision: nil, originEventID: nil, nextTaskID: nil, raw: parsed, chunked: true, chunkCount: chunkCount)
                if duplicateChunk, result.status == MemoryUpdateResult.statusBuffered {
                    return MemoryUpdateResult(updateID: updateID, status: MemoryUpdateResult.statusBuffered, revision: result.revision, message: "重复分块已忽略（幂等），等待更多分块", chunkCount: chunkCount)
                }
                return result
            } else {
                let message = "分块合并后顶层不是 JSON 对象，标记 invalid"
                recordMemoryUpdateAudit(updateID: updateID, baseRevision: nil, originEventID: nil, result: MemoryUpdateResult.statusInvalid, error: message, raw: combined, chunked: true, chunkCount: chunkCount, revisionAfter: currentRevision)
                logMemoryAudit("memory.update.chunk invalid：updateID=\(updateID) \(message)")
                return MemoryUpdateResult(updateID: updateID, status: MemoryUpdateResult.statusInvalid, revision: currentRevision, message: message, chunkCount: chunkCount)
            }
        }
        // 解析失败：若已像完整 JSON（以 } 或 ] 结尾）则明确 invalid；否则继续等待后续分块。
        if trimmed.hasSuffix("}") || trimmed.hasSuffix("]") {
            let message = "分块合并后 JSON 非法，标记 invalid"
            recordMemoryUpdateAudit(updateID: updateID, baseRevision: nil, originEventID: nil, result: MemoryUpdateResult.statusInvalid, error: message, raw: combined, chunked: true, chunkCount: chunkCount, revisionAfter: currentRevision)
            logMemoryAudit("memory.update.chunk invalid：updateID=\(updateID) \(message)")
            return MemoryUpdateResult(updateID: updateID, status: MemoryUpdateResult.statusInvalid, revision: currentRevision, message: message, chunkCount: chunkCount)
        }
        let message = duplicateChunk ? "重复分块已忽略（幂等），等待更多分块" : "已缓冲分块，等待后续分块"
        return MemoryUpdateResult(updateID: updateID, status: MemoryUpdateResult.statusBuffered, revision: currentRevision, message: message, chunkCount: chunkCount)
    }

    /// 本地记忆摘要（给本地 prompt 注入用，明确非官方云端记忆），总长受 maxChars 限制。
    public func memoryContextText(maxChars: Int = 1000, taskLimit: Int = 12) -> String {
        let budget = max(0, maxChars)
        guard budget > 0 else { return "" }
        let snapshot = memorySnapshot(limit: taskLimit)
        var lines: [String] = []
        lines.append("本地记忆 revision=\(snapshot.revision)" + (snapshot.lastUpdateID.map { " last_update_id=\($0)" } ?? "") + (snapshot.nextTaskID.map { " next_task_id=\($0)" } ?? ""))
        let reserved: Set<String> = ["revision", "last_update_id", "next_task_id"]
        for key in snapshot.keyValues.keys.sorted() where !reserved.contains(key) {
            let value = (snapshot.keyValues[key] ?? "").replacingOccurrences(of: "\n", with: " ")
            lines.append("key \(key)=\(String(value.prefix(120)))")
        }
        for task in snapshot.tasks {
            let title = task.title.replacingOccurrences(of: "\n", with: " ")
            var line = "task id=\(task.id)"
            if !task.status.isEmpty { line += " status=\(task.status)" }
            if !title.isEmpty { line += " title=\(String(title.prefix(80)))" }
            lines.append(line)
        }
        var output: [String] = []
        var used = 0
        for line in lines {
            let separator = output.isEmpty ? 0 : 1
            if used + separator >= budget { break }
            let remaining = budget - used - separator
            var clipped = line
            if clipped.count > remaining { clipped = String(clipped.prefix(max(0, remaining))) }
            guard !clipped.isEmpty else { break }
            output.append(clipped)
            used += clipped.count + separator
        }
        return output.joined(separator: "\n")
    }

    // MARK: - 迁移（先备份 → 事务 → INSERT OR IGNORE 幂等 → 失败回滚）

    public func migrateFromLegacy(
        workspacePath: String? = nil,
        notesDirectory: String? = nil,
        checkpointPath: String? = nil,
        taskQueuePath: String? = nil,
        failAfterInserts: Int? = nil
    ) -> LocalMigrationReport {
        let env = ProcessInfo.processInfo.environment
        let defaultStateDir = AppPaths.homeDirectory + "/.local/share/skydive-re"
        let dbDir = (path as NSString).deletingLastPathComponent
        let usingDefaultDB = (path == SQLiteLocalStore.defaultPath) || path.hasPrefix(defaultStateDir)
        let baseDir: String
        if usingDefaultDB {
            baseDir = defaultStateDir
        } else {
            baseDir = dbDir.isEmpty ? defaultStateDir : dbDir
        }
        let resolvedWorkspace = workspacePath
            ?? (env["SKYDIVE_WORKSPACE"]?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false ? env["SKYDIVE_WORKSPACE"] : nil)
            ?? (baseDir + "/state.json")
        let resolvedNotes = notesDirectory
            ?? (env["SKYDIVE_NOTES_DIR"]?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false ? env["SKYDIVE_NOTES_DIR"] : nil)
            ?? ((resolvedWorkspace as NSString).deletingLastPathComponent + "/notes")
        let resolvedCheckpoint = checkpointPath
            ?? (env["SKYDIVE_CHECKPOINT"]?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false ? env["SKYDIVE_CHECKPOINT"] : nil)
            ?? ((resolvedWorkspace as NSString).deletingLastPathComponent + "/checkpoint.json")
        let resolvedQueue = taskQueuePath
            ?? (env["SKYDIVE_TASK_QUEUE"]?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false ? env["SKYDIVE_TASK_QUEUE"] : nil)
            ?? ((resolvedWorkspace as NSString).deletingLastPathComponent + "/task_queue.json")

        let fm = FileManager.default
        var sourceFiles: [String] = []
        if fm.fileExists(atPath: resolvedWorkspace) { sourceFiles.append(resolvedWorkspace) }
        if fm.fileExists(atPath: resolvedNotes) { sourceFiles.append(resolvedNotes) }
        if fm.fileExists(atPath: resolvedCheckpoint) { sourceFiles.append(resolvedCheckpoint) }
        if fm.fileExists(atPath: resolvedQueue) { sourceFiles.append(resolvedQueue) }

        // 先备份（任何写入之前）；备份失败则不继续迁移。
        var backupPath: String?
        if !sourceFiles.isEmpty {
            let stamp = Int(Date().timeIntervalSince1970 * 1000)
            let backupDir = path + ".migration-backup/backup-\(stamp)-\(UUID().uuidString.prefix(6))"
            do {
                try fm.createDirectory(atPath: backupDir, withIntermediateDirectories: true)
                if fm.fileExists(atPath: resolvedWorkspace) {
                    try fm.copyItem(atPath: resolvedWorkspace, toPath: backupDir + "/state.json")
                }
                if fm.fileExists(atPath: resolvedCheckpoint) {
                    try fm.copyItem(atPath: resolvedCheckpoint, toPath: backupDir + "/checkpoint.json")
                }
                if fm.fileExists(atPath: resolvedQueue) {
                    try fm.copyItem(atPath: resolvedQueue, toPath: backupDir + "/task_queue.json")
                }
                if fm.fileExists(atPath: resolvedNotes) {
                    try fm.copyItem(atPath: resolvedNotes, toPath: backupDir + "/notes")
                }
                backupPath = backupDir
            } catch {
                let report = LocalMigrationReport(status: "failed", message: "备份失败，未迁移：\(error.localizedDescription)", sourceFiles: sourceFiles)
                recordMigrationLog(report)
                return report
            }
        }

        // 读取旧数据（损坏文件跳过，不阻断其它来源）。
        var state = WorkspaceState()
        if fm.fileExists(atPath: resolvedWorkspace) {
            state = WorkspaceStore.read(from: resolvedWorkspace)
        }
        let diskNotes = fm.fileExists(atPath: resolvedNotes) ? NotesFileStore(directory: resolvedNotes).list() : []
        let checkpoints = fm.fileExists(atPath: resolvedCheckpoint) ? TaskCheckpointStore.readAll(from: resolvedCheckpoint) : []
        let queuedTasks: [QueuedTask] = fm.fileExists(atPath: resolvedQueue) ? TaskQueueStore(path: resolvedQueue).load().tasks : []

        var tasksInserted = 0
        var notesInserted = 0
        var historyInserted = 0
        var migratedSessionIDs = Set<String>()
        var auditsInserted = 0
        var totalInserted = 0
        var skippedExisting = 0

        func inserted(_ changed: Bool) -> Bool {
            if changed { totalInserted += 1 } else { skippedExisting += 1 }
            return changed
        }

        do {
            try exec("BEGIN IMMEDIATE")
            var mutationCount = 0
            func checkFailureInjection() throws {
                mutationCount += 1
                if let failAfterInserts, mutationCount > failAfterInserts {
                    throw SQLiteLocalStoreError.injectedFailure("达到测试插入上限 \(failAfterInserts)")
                }
            }

            if !state.composerDraft.isEmpty {
                try checkFailureInjection()
                if inserted(try insertIgnore("state", columns: ["key", "value", "updated_at"], values: ["composer_draft", state.composerDraft, Date().timeIntervalSince1970])) {
                    // no category count
                }
            }
            try checkFailureInjection()
            _ = inserted(try insertIgnore("state", columns: ["key", "value", "updated_at"], values: ["notes_version", String(state.notesVersion), Date().timeIntervalSince1970]))

            // tasks + task_meta
            var taskIDs = Set<String>()
            for task in state.tasks {
                let id = task.id.uuidString
                taskIDs.insert(id)
                try checkFailureInjection()
                let payloadData = try? JSONEncoder().encode(task)
                let payload = payloadData.flatMap { String(data: $0, encoding: .utf8) } ?? ""
                if inserted(try insertIgnore("tasks", columns: ["id", "title", "prompt", "status", "dry_run", "steps", "max_steps", "summary", "created_at", "updated_at", "payload"], values: [id, task.task, task.task, task.status, task.dryRun, task.steps, task.maxSteps, task.summary, task.createdAt.timeIntervalSince1970, task.updatedAt.timeIntervalSince1970, payload])) {
                    tasksInserted += 1
                }
                let metaTries: [(String, String)] = [("status", task.status), ("dry_run", task.dryRun ? "1" : "0"), ("steps", String(task.steps)), ("max_steps", String(task.maxSteps))]
                for (key, value) in metaTries {
                    try checkFailureInjection()
                    _ = inserted(try insertIgnore("task_meta", columns: ["task_id", "key", "value", "updated_at"], values: [id, key, value, task.updatedAt.timeIntervalSince1970]))
                }
            }
            for checkpoint in checkpoints {
                let taskID = checkpoint.taskID?.uuidString ?? checkpoint.id
                try checkFailureInjection()
                let created = checkpoint.createdAt.timeIntervalSince1970
                let updated = checkpoint.updatedAt.timeIntervalSince1970
                if inserted(try insertIgnore("tasks", columns: ["id", "title", "prompt", "status", "dry_run", "steps", "max_steps", "summary", "created_at", "updated_at", "payload"], values: [taskID, String(checkpoint.prompt.prefix(80)), checkpoint.prompt, checkpoint.status, checkpoint.dryRun, checkpoint.step, checkpoint.totalSteps, checkpoint.lastActionSummary, created, updated, ""])) {
                    tasksInserted += 1
                }
                try checkFailureInjection()
                _ = inserted(try insertIgnore("task_meta", columns: ["task_id", "key", "value", "updated_at"], values: [taskID, "checkpoint_id", checkpoint.id, updated]))
                if !taskIDs.contains(taskID) {
                    try checkFailureInjection()
                    _ = inserted(try insertIgnore("tasks", columns: ["id", "title", "prompt", "status", "dry_run", "steps", "max_steps", "summary", "created_at", "updated_at", "payload"], values: [checkpoint.id, String(checkpoint.prompt.prefix(80)), checkpoint.prompt, checkpoint.status, checkpoint.dryRun, checkpoint.step, checkpoint.totalSteps, checkpoint.lastActionSummary, created, updated, ""]))
                }
                // 历史：每个 checkpoint 一个 session，conversation 条目与 history 行迁移为 history_entries/history_items。
                let sessionID = "checkpoint:\(checkpoint.id)"
                migratedSessionIDs.insert(sessionID)
                try checkFailureInjection()
                _ = inserted(try insertIgnore("history_sessions", columns: ["id", "title", "created_at", "updated_at", "metadata"], values: [sessionID, String(checkpoint.prompt.prefix(80)), created, updated, "{\"local_equivalent\":true,\"source\":\"checkpoint\",\"task_id\":\"\(taskID)\",\"checkpoint_id\":\"\(checkpoint.id)\"}"]))
                try checkFailureInjection()
                _ = inserted(try insertIgnore("task_meta", columns: ["task_id", "key", "value", "updated_at"], values: [taskID, "history_session_id", sessionID, updated]))
                try checkFailureInjection()
                _ = inserted(try insertIgnore("history_session", columns: ["id", "title", "created_at", "updated_at", "payload"], values: [sessionID, String(checkpoint.prompt.prefix(80)), created, updated, "{\"local_equivalent\":true}"]))
                try checkFailureInjection()
                _ = inserted(try insertIgnore("history_reply_state", columns: ["session_id", "reply_id", "status", "updated_at"], values: [sessionID, checkpoint.id, checkpoint.status, updated]))
                for (index, entry) in checkpoint.conversation.enumerated() {
                    let entryID = "\(sessionID):conv:\(index)"
                    let entryTime = created + Double(index) * 0.001
                    try checkFailureInjection()
                    if inserted(try insertIgnore("history_entries", columns: ["id", "session_id", "role", "text", "created_at", "metadata"], values: [entryID, sessionID, entry.role.rawValue, entry.text, entryTime, "{\"kind\":\"\(entry.kind)\"}"])) {
                        historyInserted += 1
                    }
                    try checkFailureInjection()
                    _ = inserted(try insertIgnore("history_items", columns: ["id", "session_id", "role", "kind", "text", "created_at", "updated_at", "payload"], values: [entryID, sessionID, entry.role.rawValue, entry.kind, entry.text, entryTime, entryTime, "{\"local_equivalent\":true}"]))
                }
                for (index, line) in checkpoint.history.enumerated() where checkpoint.conversation.isEmpty {
                    let entryID = "\(sessionID):hist:\(index)"
                    let entryTime = created + Double(index) * 0.001
                    try checkFailureInjection()
                    if inserted(try insertIgnore("history_entries", columns: ["id", "session_id", "role", "text", "created_at", "metadata"], values: [entryID, sessionID, "assistant", line, entryTime, "{\"kind\":\"history\"}"])) {
                        historyInserted += 1
                    }
                    try checkFailureInjection()
                    _ = inserted(try insertIgnore("history_items", columns: ["id", "session_id", "role", "kind", "text", "created_at", "updated_at", "payload"], values: [entryID, sessionID, "assistant", "history", line, entryTime, entryTime, "{\"local_equivalent\":true}"]))
                }
            }

            // notes：Markdown 文件为准，state.json 镜像补齐缺失 id。
            var noteByID: [UUID: NoteRecord] = [:]
            for note in diskNotes { noteByID[note.id] = note }
            for note in state.notes where noteByID[note.id] == nil { noteByID[note.id] = note }
            for note in noteByID.values.sorted(by: { $0.updatedAt < $1.updatedAt }) {
                let id = note.id.uuidString
                try checkFailureInjection()
                if inserted(try insertIgnore("note_files", columns: ["id", "title", "file_name", "body", "task_id", "include_in_context", "created_at", "updated_at"], values: [id, note.title, note.fileName, note.body, note.taskID?.uuidString, note.includeInContext, note.createdAt.timeIntervalSince1970, note.updatedAt.timeIntervalSince1970])) {
                    notesInserted += 1
                }
            }

            // local task queue JSON（若存在）迁移为 tasks/pending 记录。
            for queued in queuedTasks {
                let id = queued.id.uuidString
                try checkFailureInjection()
                let payload = (try? JSONEncoder().encode(queued)).flatMap { String(data: $0, encoding: .utf8) } ?? ""
                if inserted(try insertIgnore("tasks", columns: ["id", "title", "prompt", "status", "dry_run", "steps", "max_steps", "summary", "created_at", "updated_at", "payload"], values: [id, queued.title, queued.prompt, queued.status.rawValue, queued.dryRun, queued.steps, queued.maxSteps, queued.resultSummary, queued.createdAt.timeIntervalSince1970, queued.updatedAt.timeIntervalSince1970, payload])) {
                    tasksInserted += 1
                }
                if queued.status == .queued {
                    try checkFailureInjection()
                    _ = inserted(try insertIgnore("pending", columns: ["id", "kind", "payload", "created_at"], values: [id, "task", queued.prompt, queued.createdAt.timeIntervalSince1970]))
                }
            }

            // 审计/反馈 → local_audit（稳定 id 保证幂等）。
            for audit in state.audit {
                try checkFailureInjection()
                if inserted(try insertIgnore("local_audit", columns: ["id", "kind", "message", "created_at"], values: [audit.id.uuidString, audit.kind, audit.message, audit.timestamp.timeIntervalSince1970])) {
                    auditsInserted += 1
                }
            }
            for feedback in state.feedback {
                try checkFailureInjection()
                if inserted(try insertIgnore("local_audit", columns: ["id", "kind", "message", "created_at"], values: ["feedback:\(feedback.id.uuidString)", "feedback", feedback.message, feedback.createdAt.timeIntervalSince1970])) {
                    auditsInserted += 1
                }
            }

            if historyInserted > 0 {
                let now = Date().timeIntervalSince1970
                for sessionID in migratedSessionIDs {
                    try bumpHistoryRevision(sessionID: sessionID, now: now)
                }
            }
            try exec("COMMIT")
        } catch {
            _ = try? exec("ROLLBACK")
            let report = LocalMigrationReport(
                status: "failed",
                message: "迁移失败已回滚：\(error.localizedDescription)",
                backupPath: backupPath,
                sourceFiles: sourceFiles
            )
            recordMigrationLog(report)
            return report
        }

        let report = LocalMigrationReport(
            status: sourceFiles.isEmpty ? "noop" : (totalInserted == 0 ? "noop" : "ok"),
            message: sourceFiles.isEmpty ? "没有发现旧 JSON/Markdown/检查点文件，无需迁移" : (totalInserted == 0 ? "旧数据已存在，本次幂等跳过" : "迁移完成"),
            backupPath: backupPath,
            tasksInserted: tasksInserted,
            notesInserted: notesInserted,
            historyEntriesInserted: historyInserted,
            auditsInserted: auditsInserted,
            totalInserted: totalInserted,
            skippedExisting: skippedExisting,
            sourceFiles: sourceFiles
        )
        recordMigrationLog(report)
        return report
    }

    private func recordMigrationLog(_ report: LocalMigrationReport) {
        let id = UUID().uuidString
        let now = Date().timeIntervalSince1970
        _ = try? run("INSERT OR IGNORE INTO migration_log (id, source, migrated_count, status, message, created_at) VALUES (?, ?, ?, ?, ?, ?)", [id, report.sourceFiles.first ?? "none", report.totalInserted, report.status, report.message, now])
    }

    // MARK: - 运行时笔记/任务同步（不覆盖迁移已有数据；运行时显式更新才 upsert）

    private static let upsertTaskSQL = """
    INSERT INTO tasks (id, title, prompt, status, dry_run, steps, max_steps, summary, created_at, updated_at, payload)
    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
    ON CONFLICT(id) DO UPDATE SET title=excluded.title, prompt=excluded.prompt, status=excluded.status,
        dry_run=excluded.dry_run, steps=excluded.steps, max_steps=excluded.max_steps, summary=excluded.summary,
        created_at=excluded.created_at, updated_at=excluded.updated_at, payload=excluded.payload
    """

    private static let upsertNoteSQL = """
    INSERT INTO note_files (id, title, file_name, body, task_id, include_in_context, created_at, updated_at)
    VALUES (?, ?, ?, ?, ?, ?, ?, ?)
    ON CONFLICT(id) DO UPDATE SET title=excluded.title, file_name=excluded.file_name, body=excluded.body,
        task_id=excluded.task_id, include_in_context=excluded.include_in_context,
        created_at=excluded.created_at, updated_at=excluded.updated_at
    """

    private func taskPayloadJSON(_ task: TaskRecord) -> String {
        guard let data = try? JSONEncoder().encode(task) else { return "" }
        return String(data: data, encoding: .utf8) ?? ""
    }

    private func upsertTaskRow(_ task: TaskRecord) throws {
        try run(Self.upsertTaskSQL, [
            task.id.uuidString, task.task, task.task, task.status, task.dryRun,
            task.steps, task.maxSteps, task.summary,
            task.createdAt.timeIntervalSince1970, task.updatedAt.timeIntervalSince1970,
            taskPayloadJSON(task)
        ])
    }

    private func upsertNoteRow(_ note: NoteRecord) throws {
        try run(Self.upsertNoteSQL, [
            note.id.uuidString, note.title, note.fileName, note.body, note.taskID?.uuidString,
            note.includeInContext, note.createdAt.timeIntervalSince1970, note.updatedAt.timeIntervalSince1970
        ])
    }

    public func upsertTask(_ task: TaskRecord) throws {
        try upsertTaskRow(task)
    }

    public func deleteTaskRow(id: UUID) throws {
        _ = try run("DELETE FROM tasks WHERE id = ?", [id.uuidString])
    }

    public func clearTaskRows() throws {
        _ = try run("DELETE FROM tasks")
    }

    public func upsertNote(_ note: NoteRecord) throws {
        try upsertNoteRow(note)
    }

    public func deleteNoteRow(id: UUID) throws {
        _ = try run("DELETE FROM note_files WHERE id = ?", [id.uuidString])
    }

    public func clearNoteRows() throws {
        _ = try run("DELETE FROM note_files")
    }

    /// 事务覆盖 note_files 镜像（用于 reloadNotesFromDisk 镜像同步）。
    public func replaceNoteRows(_ notes: [NoteRecord]) throws {
        try exec("BEGIN IMMEDIATE")
        do {
            _ = try run("DELETE FROM note_files")
            for note in notes { try upsertNoteRow(note) }
            try exec("COMMIT")
        } catch {
            _ = try? exec("ROLLBACK")
            throw error
        }
    }

    /// 事务覆盖 tasks/note_files 两张镜像表（启动时 syncAll 用）。
    public func syncMirror(tasks: [TaskRecord], notes: [NoteRecord]) throws {
        try exec("BEGIN IMMEDIATE")
        do {
            _ = try run("DELETE FROM tasks")
            _ = try run("DELETE FROM note_files")
            for task in tasks { try upsertTaskRow(task) }
            for note in notes { try upsertNoteRow(note) }
            try exec("COMMIT")
        } catch {
            _ = try? exec("ROLLBACK")
            throw error
        }
    }

    // MARK: - 附件分块存储（本地等价）

    @discardableResult
    public func storeAttachment(id: String? = nil, name: String, data: Data, chunkSize: Int = 256 * 1024, transferID: String? = nil) throws -> StoredAttachment {
        let attachmentID = id ?? UUID().uuidString
        let size = max(1, min(1024 * 1024, chunkSize))
        let now = Date().timeIntervalSince1970
        if let existing = try attachmentInfo(id: attachmentID) {
            return existing
        }
        let chunks: [String]
        if data.isEmpty {
            chunks = [""]
        } else {
            var result: [String] = []
            var offset = 0
            while offset < data.count {
                let end = min(data.count, offset + size)
                let slice = data.subdata(in: offset..<end)
                result.append(slice.base64EncodedString())
                offset = end
            }
            chunks = result
        }
        try exec("BEGIN IMMEDIATE")
        do {
            try run("INSERT OR IGNORE INTO attachments (id, name, transfer_id, size, chunk_count, status, created_at, updated_at, payload) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)", [attachmentID, name, transferID, data.count, chunks.count, "ready", now, now, "{\"local_equivalent\":true,\"encoding\":\"base64\"}"])
            for (index, chunk) in chunks.enumerated() {
                try run("INSERT OR IGNORE INTO attachment_chunks (attachment_id, chunk_index, transfer_id, data, created_at) VALUES (?, ?, ?, ?, ?)", [attachmentID, index, transferID, chunk, now])
            }
            try exec("COMMIT")
        } catch {
            _ = try? exec("ROLLBACK")
            throw error
        }
        return StoredAttachment(id: attachmentID, name: name, chunkCount: chunks.count, totalBytes: data.count, createdAt: now)
    }

    public func attachmentInfo(id: String) throws -> StoredAttachment? {
        var result: StoredAttachment?
        try query("SELECT id, name, chunk_count, size, created_at FROM attachments WHERE id = ? LIMIT 1", [id]) { stmt in
            result = StoredAttachment(
                id: text(stmt, 0) ?? id,
                name: text(stmt, 1) ?? "",
                chunkCount: Int(sqlite3_column_int64(stmt, 2)),
                totalBytes: Int(sqlite3_column_int64(stmt, 3)),
                createdAt: sqlite3_column_double(stmt, 4)
            )
        }
        return result
    }

    public func readAttachmentData(id: String) throws -> Data? {
        guard try attachmentInfo(id: id) != nil else { return nil }
        var chunks: [(Int, String)] = []
        try query("SELECT chunk_index, data FROM attachment_chunks WHERE attachment_id = ? ORDER BY chunk_index ASC", [id]) { stmt in
            chunks.append((Int(sqlite3_column_int64(stmt, 0)), text(stmt, 1) ?? ""))
        }
        if chunks.isEmpty { return Data() }
        var data = Data()
        for (_, chunk) in chunks {
            if let decoded = Data(base64Encoded: chunk) {
                data.append(decoded)
            } else if let raw = chunk.data(using: .utf8) {
                data.append(raw)
            }
        }
        return data
    }

    public func attachmentChunks(id: String) throws -> [OfficialHistoryAttachmentChunk] {
        var chunks: [(Int, String)] = []
        try query("SELECT chunk_index, data FROM attachment_chunks WHERE attachment_id = ? ORDER BY chunk_index ASC", [id]) { stmt in
            chunks.append((Int(sqlite3_column_int64(stmt, 0)), text(stmt, 1) ?? ""))
        }
        let count = chunks.count
        return chunks.map { index, data in
            OfficialHistoryAttachmentChunk(transferID: nil, attachmentID: id, index: index, count: count, data: data)
        }
    }

    /// 处理 OfficialAppEvent 的 attachmentRequest 本地等价响应：返回 chunk 序列或 unavailable。
    public func respondToAttachmentRequest(_ request: OfficialHistoryAttachmentRequest, transferID explicitTransferID: String? = nil) -> [OfficialAppEvent] {
        let transferID = explicitTransferID ?? request.transferID ?? UUID().uuidString
        let attachmentID = request.attachmentID ?? ""
        let now = Date().timeIntervalSince1970
        let foundInfo: StoredAttachment? = (try? attachmentInfo(id: attachmentID)) ?? nil
        guard !attachmentID.isEmpty, let info = foundInfo else {
            _ = try? run("INSERT OR REPLACE INTO attachment_transfers (transfer_id, attachment_id, status, next_index, total_count, updated_at, error) VALUES (?, ?, ?, ?, ?, ?, ?)", [transferID, attachmentID, "unavailable", 0, 0, now, "本地 SQLite 无该附件"])
            return [.attachmentUnavailable(OfficialHistoryAttachmentUnavailable(transferID: transferID, attachmentID: attachmentID, reason: "本地 SQLite 无该附件（本地等价，无官方历史服务）"))]
        }
        let chunks = (try? attachmentChunks(id: attachmentID)) ?? []
        if chunks.isEmpty {
            _ = try? run("INSERT OR REPLACE INTO attachment_transfers (transfer_id, attachment_id, status, next_index, total_count, updated_at, error) VALUES (?, ?, ?, ?, ?, ?, ?)", [transferID, attachmentID, "unavailable", 0, 0, now, "附件无分块数据"])
            return [.attachmentUnavailable(OfficialHistoryAttachmentUnavailable(transferID: transferID, attachmentID: attachmentID, reason: "附件无分块数据"))]
        }
        _ = try? run("INSERT OR REPLACE INTO attachment_transfers (transfer_id, attachment_id, status, next_index, total_count, updated_at, error) VALUES (?, ?, ?, ?, ?, ?, ?)", [transferID, attachmentID, "ready", chunks.count, info.chunkCount, now, nil])
        return chunks.map { chunk in
            .attachmentChunk(OfficialHistoryAttachmentChunk(transferID: transferID, attachmentID: attachmentID, index: chunk.index, count: chunk.count, data: chunk.data))
        }
    }

    /// 记录对端分块（本地等价：base64/字符串直接落入附件分块表，用于本地回放/测试）。
    /// 收齐最后一块后把 attachments/attachment_transfers 标记 ready 并回填 size/chunk_count/status。
    @discardableResult
    public func ingestAttachmentChunk(_ chunk: OfficialHistoryAttachmentChunk) -> Bool {
        guard let attachmentID = chunk.attachmentID, !attachmentID.isEmpty else { return false }
        let index = max(0, chunk.index ?? 0)
        let count = max(1, chunk.count ?? 1)
        let transferID = chunk.transferID ?? "local-\(attachmentID)"
        let now = Date().timeIntervalSince1970
        do {
            try exec("BEGIN IMMEDIATE")
            try run("INSERT OR IGNORE INTO attachments (id, name, transfer_id, size, chunk_count, status, created_at, updated_at, payload) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)", [attachmentID, attachmentID, transferID, 0, count, "streaming", now, now, "{\"local_equivalent\":true}"])
            try run("INSERT OR REPLACE INTO attachment_chunks (attachment_id, chunk_index, transfer_id, data, created_at) VALUES (?, ?, ?, ?, ?)", [attachmentID, index, transferID, chunk.data ?? "", now])
            // 统计已收齐的分块及总字节（base64 可解码时按真实字节计）。
            var received = 0
            var totalCount = count
            var totalBytes = 0
            try query("SELECT data FROM attachment_chunks WHERE attachment_id = ?", [attachmentID]) { stmt in
                received += 1
                let raw = text(stmt, 0) ?? ""
                if let decoded = Data(base64Encoded: raw) {
                    totalBytes += decoded.count
                } else {
                    totalBytes += raw.data(using: .utf8)?.count ?? 0
                }
            }
            var storedTotalCount = 0
            try query("SELECT chunk_count FROM attachments WHERE id = ? LIMIT 1", [attachmentID]) { stmt in
                storedTotalCount = Int(sqlite3_column_int64(stmt, 0))
            }
            totalCount = max(count, storedTotalCount, received)
            let complete = received >= totalCount && totalCount > 0
            let attachmentStatus = complete ? "ready" : "streaming"
            let transferStatus = complete ? "ready" : "streaming"
            try run("UPDATE attachments SET size = ?, chunk_count = ?, status = ?, updated_at = ? WHERE id = ?", [totalBytes, totalCount, attachmentStatus, now, attachmentID])
            try run("INSERT OR REPLACE INTO attachment_transfers (transfer_id, attachment_id, status, next_index, total_count, updated_at, error) VALUES (?, ?, ?, ?, ?, ?, ?)", [transferID, attachmentID, transferStatus, complete ? totalCount : received, totalCount, now, nil])
            try exec("COMMIT")
            return true
        } catch {
            _ = try? exec("ROLLBACK")
            return false
        }
    }

    public func attachmentStatus(id: String) -> String? {
        var status: String?
        try? query("SELECT status FROM attachments WHERE id = ? LIMIT 1", [id]) { stmt in
            status = text(stmt, 0)
        }
        return status
    }

    public func attachmentTransfer(transferID: String) -> [String: String]? {
        var row: [String: String]?
        try? query("SELECT transfer_id, attachment_id, status, next_index, total_count, error FROM attachment_transfers WHERE transfer_id = ? LIMIT 1", [transferID]) { stmt in
            row = [
                "transfer_id": text(stmt, 0) ?? "",
                "attachment_id": text(stmt, 1) ?? "",
                "status": text(stmt, 2) ?? "",
                "next_index": String(sqlite3_column_int64(stmt, 3)),
                "total_count": String(sqlite3_column_int64(stmt, 4)),
                "error": text(stmt, 5) ?? ""
            ]
        }
        return row
    }

    /// 入站 attachmentUnavailable：本地标记 transfer/attachment 为 unavailable（不联网）。
    @discardableResult
    public func markAttachmentUnavailable(_ payload: OfficialHistoryAttachmentUnavailable) -> Bool {
        let now = Date().timeIntervalSince1970
        let reason = payload.reason ?? "对端标记附件不可用"
        let transferID = payload.transferID ?? ""
        var attachmentID = payload.attachmentID
        if attachmentID == nil, !transferID.isEmpty {
            try? query("SELECT attachment_id FROM attachment_transfers WHERE transfer_id = ? LIMIT 1", [transferID]) { stmt in
                attachmentID = text(stmt, 0)
            }
        }
        guard !transferID.isEmpty || attachmentID?.isEmpty == false else { return false }
        do {
            try exec("BEGIN IMMEDIATE")
            if !transferID.isEmpty {
                let existing = attachmentTransfer(transferID: transferID)
                let nextIndex = Int(existing?["next_index"] ?? "0") ?? 0
                let totalCount = Int(existing?["total_count"] ?? "0") ?? 0
                try run("INSERT OR REPLACE INTO attachment_transfers (transfer_id, attachment_id, status, next_index, total_count, updated_at, error) VALUES (?, ?, ?, ?, ?, ?, ?)", [transferID, attachmentID, "unavailable", nextIndex, totalCount, now, reason])
            }
            if let attachmentID, !attachmentID.isEmpty {
                var exists = false
                try query("SELECT 1 FROM attachments WHERE id = ? LIMIT 1", [attachmentID]) { _ in exists = true }
                if exists {
                    try run("UPDATE attachments SET status = ?, updated_at = ?, payload = ? WHERE id = ?", ["unavailable", now, "{\"local_equivalent\":true,\"unavailable\":true}", attachmentID])
                }
            }
            try exec("COMMIT")
            return true
        } catch {
            _ = try? exec("ROLLBACK")
            return false
        }
    }

    /// 取消附件传输：标记 cancelled 并返回 attachmentUnavailable 本地等价事件。
    public func cancelAttachmentTransfer(transferID: String, reason: String = "本地取消") -> OfficialAppEvent? {
        var attachmentID: String?
        try? query("SELECT attachment_id FROM attachment_transfers WHERE transfer_id = ? LIMIT 1", [transferID]) { stmt in
            attachmentID = text(stmt, 0)
        }
        let now = Date().timeIntervalSince1970
        _ = try? run("INSERT OR REPLACE INTO attachment_transfers (transfer_id, attachment_id, status, next_index, total_count, updated_at, error) VALUES (?, ?, ?, ?, ?, ?, ?)", [transferID, attachmentID, "cancelled", 0, 0, now, reason])
        guard attachmentID != nil else { return nil }
        return .attachmentUnavailable(OfficialHistoryAttachmentUnavailable(transferID: transferID, attachmentID: attachmentID, reason: reason))
    }

    public func attachmentTransfers() -> [[String: String]] {
        var rows: [[String: String]] = []
        try? query("SELECT transfer_id, attachment_id, status, next_index, total_count, error FROM attachment_transfers ORDER BY updated_at DESC") { stmt in
            rows.append([
                "transfer_id": text(stmt, 0) ?? "",
                "attachment_id": text(stmt, 1) ?? "",
                "status": text(stmt, 2) ?? "",
                "next_index": String(sqlite3_column_int64(stmt, 3)),
                "total_count": String(sqlite3_column_int64(stmt, 4)),
                "error": text(stmt, 5) ?? ""
            ])
        }
        return rows
    }
}

// MARK: - Tool 回调事件（本地等价）

public struct LocalToolResult: Equatable, Sendable {
    public var callID: String?
    public var name: String
    public var ok: Bool
    public var result: OfficialJSONValue?
    public var error: String?
    public var timestamp: Double
    public var localEquivalent: Bool

    public init(callID: String? = nil, name: String, ok: Bool, result: OfficialJSONValue? = nil, error: String? = nil, timestamp: Double = Date().timeIntervalSince1970, localEquivalent: Bool = true) {
        self.callID = callID
        self.name = name
        self.ok = ok
        self.result = result
        self.error = error
        self.timestamp = timestamp
        self.localEquivalent = localEquivalent
    }

    public var jsonValue: OfficialJSONValue {
        var object: [String: OfficialJSONValue] = [
            "ok": .bool(ok),
            "name": .string(name),
            "local_equivalent": .bool(localEquivalent),
            "timestamp": .number(timestamp)
        ]
        if let callID { object["callID"] = .string(callID) }
        if let result { object["result"] = result }
        if let error { object["error"] = .string(error) }
        return .object(object)
    }

    public func payloadJSONString() -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(jsonValue), let string = String(data: data, encoding: .utf8) else {
            return "{\"ok\":\(ok),\"local_equivalent\":true}"
        }
        return string
    }
}

/// 本地 tool.call 回调分发：处理本地笔记/任务/历史查询，记录 tool_events 与审计，产出 tool.result.submit 本地等价载荷。
public final class LocalToolDispatcher {
    public let store: SQLiteLocalStore
    public let notesStore: NotesFileStore
    /// 生产 UI/工具路径注入权威源 workspace；为 nil 仅用于离线旧构造回退。
    public let workspace: WorkspaceStore?
    public var queueProvider: (() -> [QueuedTask])?
    public var telemetryProvider: (() -> LocalTelemetrySample?)?

    public init(
        store: SQLiteLocalStore,
        notesStore: NotesFileStore? = nil,
        notesDirectory: String? = nil,
        workspace: WorkspaceStore? = nil
    ) {
        self.store = store
        self.workspace = workspace
        if let notesStore {
            self.notesStore = notesStore
        } else if let notesDirectory {
            self.notesStore = NotesFileStore(directory: notesDirectory)
        } else {
            self.notesStore = NotesFileStore(directory: NotesFileStore.defaultDirectory())
        }
    }

    private func normalizedName(_ raw: String) -> String {
        let lower = raw.lowercased()
        return lower.replacingOccurrences(of: ".", with: "").replacingOccurrences(of: "_", with: "").replacingOccurrences(of: "-", with: "")
    }

    private func argument(_ name: String, in value: OfficialJSONValue?) -> OfficialJSONValue? {
        guard case .object(let object)? = value else { return nil }
        if let hit = object[name] { return hit }
        let lowered = name.lowercased()
        return object.first(where: { $0.key.lowercased() == lowered })?.value
    }

    private func stringArgument(_ name: String, in value: OfficialJSONValue?) -> String? {
        argument(name, in: value)?.stringValue
    }

    private func existingToolEvent(callID: String) -> SQLiteToolEventRecord? {
        var row: SQLiteToolEventRecord?
        try? store.query("SELECT id, call_id, name, arguments, result, ok, local_equivalent, created_at FROM tool_events WHERE call_id = ? ORDER BY created_at ASC LIMIT 1", [callID]) { stmt in
            row = SQLiteToolEventRecord(
                id: store.text(stmt, 0) ?? "",
                callID: store.text(stmt, 1),
                name: store.text(stmt, 2) ?? "",
                argumentsJSON: store.text(stmt, 3) ?? "",
                resultJSON: store.text(stmt, 4) ?? "",
                ok: sqlite3_column_int(stmt, 5) != 0,
                localEquivalent: sqlite3_column_int(stmt, 6) != 0,
                createdAt: sqlite3_column_double(stmt, 7)
            )
        }
        return row
    }

    private func resultFromStoredToolEvent(_ record: SQLiteToolEventRecord) -> LocalToolResult {
        var parsedResult: OfficialJSONValue?
        var parsedError: String?
        if let data = record.resultJSON.data(using: .utf8),
           let value = try? JSONDecoder().decode(OfficialJSONValue.self, from: data),
           case .object(let object) = value {
            parsedResult = object["result"]
            parsedError = object["error"]?.stringValue
        }
        return LocalToolResult(
            callID: record.callID,
            name: record.name,
            ok: record.ok,
            result: parsedResult,
            error: parsedError,
            timestamp: record.createdAt,
            localEquivalent: true
        )
    }

    public func handle(_ event: OfficialToolEvent) -> LocalToolResult {
        let name = event.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let normalized = normalizedName(name)
        let args = event.arguments
        let now = Date().timeIntervalSince1970
        // callID 幂等：同一 call 重放直接返回已记录结果，不重复执行/写入 tool_events。
        if let callID = event.callID?.trimmingCharacters(in: .whitespacesAndNewlines), !callID.isEmpty,
           let existing = existingToolEvent(callID: callID) {
            return resultFromStoredToolEvent(existing)
        }
        let result: LocalToolResult

        switch normalized {
        case "noteslist", "notelist", "listnotes":
            let query = stringArgument("query", in: args)?.lowercased() ?? ""
            let sourceNotes = workspace?.notes() ?? notesStore.list()
            let notes = sourceNotes.filter { query.isEmpty || $0.title.lowercased().contains(query) || $0.body.lowercased().contains(query) }
            let items: [OfficialJSONValue] = notes.prefix(100).map { note in
                .object([
                    "id": .string(note.id.uuidString),
                    "title": .string(note.title),
                    "file_name": .string(note.fileName ?? ""),
                    "updated_at": .number(note.updatedAt.timeIntervalSince1970)
                ])
            }
            let sourceText = workspace != nil ? "工作区笔记（权威源，本地等价）" : "本地 notes 目录（本地等价）"
            result = LocalToolResult(callID: event.callID, name: name, ok: true, result: .object(["notes": .array(items), "count": .number(Double(items.count)), "source": .string(sourceText)]), timestamp: now)

        case "notesread", "noteread", "readnote":
            let target = stringArgument("id", in: args) ?? stringArgument("target", in: args) ?? stringArgument("file_name", in: args) ?? ""
            guard !target.isEmpty else {
                result = LocalToolResult(callID: event.callID, name: name, ok: false, error: "notes.read 需要 id/target/file_name", timestamp: now)
                break
            }
            let foundNote: NoteRecord?
            if let workspace {
                foundNote = workspace.findNote(reference: target)
            } else {
                foundNote = notesStore.find(reference: target)
            }
            if let note = foundNote {
                result = LocalToolResult(callID: event.callID, name: name, ok: true, result: .object([
                    "id": .string(note.id.uuidString),
                    "title": .string(note.title),
                    "body": .string(note.body),
                    "file_name": .string(note.fileName ?? ""),
                    "local_equivalent": .bool(true)
                ]), timestamp: now)
            } else {
                result = LocalToolResult(callID: event.callID, name: name, ok: false, error: "未找到本地笔记：\(target)", timestamp: now)
            }

        case "noteswrite", "notewrite", "writenote", "notescreate", "notecreate":
            let title = stringArgument("title", in: args) ?? "新笔记"
            let body = stringArgument("body", in: args) ?? stringArgument("text", in: args) ?? ""
            let idString = stringArgument("id", in: args)
            if let workspace {
                if let idString, let id = UUID(uuidString: idString), workspace.note(id: id) != nil,
                   let updated = workspace.updateNote(id: id, title: title, body: body) {
                    result = LocalToolResult(callID: event.callID, name: name, ok: true, result: .object([
                        "id": .string(updated.id.uuidString),
                        "title": .string(updated.title),
                        "file_name": .string(updated.fileName ?? ""),
                        "updated": .bool(true),
                        "local_equivalent": .bool(true)
                    ]), timestamp: now)
                } else if let created = workspace.createNote(title: title, body: body) {
                    result = LocalToolResult(callID: event.callID, name: name, ok: true, result: .object([
                        "id": .string(created.id.uuidString),
                        "title": .string(created.title),
                        "file_name": .string(created.fileName ?? ""),
                        "created": .bool(true),
                        "local_equivalent": .bool(true)
                    ]), timestamp: now)
                } else {
                    result = LocalToolResult(callID: event.callID, name: name, ok: false, error: "写入工作区笔记失败", timestamp: now)
                }
            } else {
                do {
                    if let idString, let id = UUID(uuidString: idString), notesStore.read(id: id) != nil,
                       let updated = try notesStore.update(id: id, title: title, body: body) {
                        try? store.upsertNote(updated)
                        result = LocalToolResult(callID: event.callID, name: name, ok: true, result: .object([
                            "id": .string(updated.id.uuidString),
                            "title": .string(updated.title),
                            "file_name": .string(updated.fileName ?? ""),
                            "updated": .bool(true),
                            "local_equivalent": .bool(true)
                        ]), timestamp: now)
                    } else {
                        let created = try notesStore.create(title: title, body: body)
                        try? store.upsertNote(created)
                        result = LocalToolResult(callID: event.callID, name: name, ok: true, result: .object([
                            "id": .string(created.id.uuidString),
                            "title": .string(created.title),
                            "file_name": .string(created.fileName ?? ""),
                            "created": .bool(true),
                            "local_equivalent": .bool(true)
                        ]), timestamp: now)
                    }
                } catch {
                    result = LocalToolResult(callID: event.callID, name: name, ok: false, error: "写入本地笔记失败：\(error.localizedDescription)", timestamp: now)
                }
            }

        case "notesappend", "noteappend", "appendnote":
            let target = stringArgument("id", in: args) ?? stringArgument("target", in: args) ?? ""
            let text = stringArgument("text", in: args) ?? ""
            guard !target.isEmpty, !text.isEmpty else {
                result = LocalToolResult(callID: event.callID, name: name, ok: false, error: "notes.append 需要 target/id 与 text", timestamp: now)
                break
            }
            if let workspace {
                if let note = workspace.findNote(reference: target), let updated = workspace.appendNote(id: note.id, text: text) {
                    result = LocalToolResult(callID: event.callID, name: name, ok: true, result: .object([
                        "id": .string(updated.id.uuidString),
                        "title": .string(updated.title),
                        "file_name": .string(updated.fileName ?? ""),
                        "appended": .bool(true),
                        "local_equivalent": .bool(true)
                    ]), timestamp: now)
                } else {
                    result = LocalToolResult(callID: event.callID, name: name, ok: false, error: "未找到工作区笔记或追加失败：\(target)", timestamp: now)
                }
            } else {
                if let note = notesStore.find(reference: target), let updated = try? notesStore.append(id: note.id, text: text) {
                    try? store.upsertNote(updated)
                    result = LocalToolResult(callID: event.callID, name: name, ok: true, result: .object([
                        "id": .string(updated.id.uuidString),
                        "title": .string(updated.title),
                        "file_name": .string(updated.fileName ?? ""),
                        "appended": .bool(true),
                        "local_equivalent": .bool(true)
                    ]), timestamp: now)
                } else {
                    result = LocalToolResult(callID: event.callID, name: name, ok: false, error: "未找到本地笔记或追加失败：\(target)", timestamp: now)
                }
            }

        case "taskslist", "tasklist", "listtasks":
            if let workspace {
                let tasks = Array(workspace.tasks().prefix(100))
                let items: [OfficialJSONValue] = tasks.map { task in
                    .object([
                        "id": .string(task.id.uuidString),
                        "title": .string(task.task),
                        "status": .string(task.status),
                        "steps": .number(Double(task.steps))
                    ])
                }
                result = LocalToolResult(callID: event.callID, name: name, ok: true, result: .object(["tasks": .array(items), "count": .number(Double(items.count)), "source": .string("工作区任务（权威源，本地等价）")]), timestamp: now)
            } else {
                let tasks = store.taskRecords(limit: 100)
                let items: [OfficialJSONValue] = tasks.map { task in
                    .object([
                        "id": .string(task.id),
                        "title": .string(task.title),
                        "status": .string(task.status),
                        "steps": .number(Double(task.steps))
                    ])
                }
                result = LocalToolResult(callID: event.callID, name: name, ok: true, result: .object(["tasks": .array(items), "count": .number(Double(items.count)), "source": .string("本地 SQLite tasks 表（本地等价）")]), timestamp: now)
            }

        case "historylist", "listhistory":
            let limit = min(200, max(1, Int(argument("limit", in: args)?.doubleValue ?? 50)))
            let entries = store.localHistoryEntries(limit: limit)
            let items: [OfficialJSONValue] = entries.map { row in
                .object([
                    "id": .string(row["id"] ?? ""),
                    "session_id": .string(row["session_id"] ?? ""),
                    "role": .string(row["role"] ?? ""),
                    "text": .string(row["text"] ?? "")
                ])
            }
            result = LocalToolResult(callID: event.callID, name: name, ok: true, result: .object(["entries": .array(items), "count": .number(Double(items.count)), "source": .string("本地 SQLite history_entries 表（本地等价）")]), timestamp: now)

        case "queuelist", "listqueue":
            let tasks = queueProvider?() ?? []
            let items: [OfficialJSONValue] = tasks.map { task in
                .object([
                    "id": .string(task.id.uuidString),
                    "title": .string(task.title),
                    "status": .string(task.status.rawValue)
                ])
            }
            result = LocalToolResult(callID: event.callID, name: name, ok: true, result: .object(["tasks": .array(items), "count": .number(Double(items.count)), "source": .string("本地任务队列（本地等价）")]), timestamp: now)

        case "telemetrylatest", "latesttelemetry":
            if let sample = telemetryProvider?() {
                result = LocalToolResult(callID: event.callID, name: name, ok: true, result: .object([
                    "local_model_round_trip_ms": sample.modelRoundTripMs.map { .number($0) } ?? .null,
                    "frame_capture_ms": sample.frameCaptureMs.map { .number($0) } ?? .null,
                    "action_duration_ms": sample.actionDurationMs.map { .number($0) } ?? .null,
                    "note": .string(LocalTelemetrySample.disclaimer),
                    "local_equivalent": .bool(true)
                ]), timestamp: now)
            } else {
                result = LocalToolResult(callID: event.callID, name: name, ok: false, error: "暂无本地遥测样本", timestamp: now)
            }

        default:
            result = LocalToolResult(callID: event.callID, name: name, ok: false, error: "未知本地工具：\(name)（本地等价仅支持 notes.*/tasks.list/history.list/queue.list/telemetry.latest）", timestamp: now)
        }

        let argsJSON: String = {
            guard let args, let data = try? JSONEncoder().encode(args), let string = String(data: data, encoding: .utf8) else { return "{}" }
            return string
        }()
        _ = try? store.run("INSERT OR IGNORE INTO tool_events (id, call_id, name, arguments, result, ok, local_equivalent, created_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?)", [UUID().uuidString, event.callID, name, argsJSON, result.payloadJSONString(), result.ok, true, now])
        store.saveAudit(kind: "tool.result.submit", message: "本地等价 tool=\(name) callID=\(event.callID ?? "-") ok=\(result.ok)")
        return result
    }

    public func recentToolEvents(limit: Int = 100) -> [SQLiteToolEventRecord] {
        var rows: [SQLiteToolEventRecord] = []
        try? store.query("SELECT id, call_id, name, arguments, result, ok, local_equivalent, created_at FROM tool_events ORDER BY created_at DESC LIMIT ?", [max(0, limit)]) { stmt in
            rows.append(SQLiteToolEventRecord(
                id: store.text(stmt, 0) ?? "",
                callID: store.text(stmt, 1),
                name: store.text(stmt, 2) ?? "",
                argumentsJSON: store.text(stmt, 3) ?? "",
                resultJSON: store.text(stmt, 4) ?? "",
                ok: sqlite3_column_int(stmt, 5) != 0,
                localEquivalent: true,
                createdAt: sqlite3_column_double(stmt, 7)
            ))
        }
        return rows
    }
}

// MARK: - 本地事件桥（把能产生的附件/历史/tool 事件走本地 SQLite 等价，不接官方服务）

public struct LocalOutboundEvent: Equatable, Sendable {
    /// 本地等价线协议类型（例如 memory.attachment.chunk / tool.result.submit）；不是官方服务端回执。
    public let wireType: String
    public let payloadJSON: String
    public let event: OfficialAppEvent?

    public init(wireType: String, payloadJSON: String, event: OfficialAppEvent? = nil) {
        self.wireType = wireType
        self.payloadJSON = payloadJSON
        self.event = event
    }
}

public final class LocalEventResponder {
    public let store: SQLiteLocalStore
    public let toolDispatcher: LocalToolDispatcher

    public init(
        store: SQLiteLocalStore,
        notesDirectory: String? = nil,
        notesStore: NotesFileStore? = nil,
        workspace: WorkspaceStore? = nil
    ) {
        self.store = store
        self.toolDispatcher = LocalToolDispatcher(store: store, notesStore: notesStore, notesDirectory: notesDirectory, workspace: workspace)
    }

    public func handle(_ event: OfficialAppEvent) -> [LocalOutboundEvent] {
        switch event {
        case .attachmentRequest(let request):
            let events = store.respondToAttachmentRequest(request)
            return events.map { response in
                let wireName: String
                switch response {
                case .attachmentChunk: wireName = OfficialAppEventKind.attachmentChunk.wireName
                case .attachmentUnavailable: wireName = OfficialAppEventKind.attachmentUnavailable.wireName
                default: wireName = "memory.attachment.local"
                }
                let data = (try? JSONEncoder().encode(response)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
                return LocalOutboundEvent(wireType: wireName, payloadJSON: data, event: response)
            }
        case .attachmentChunk(let chunk):
            let ok = store.ingestAttachmentChunk(chunk)
            let payload = "{\"stored\":\(ok ? "true" : "false"),\"local_equivalent\":true}"
            return [LocalOutboundEvent(wireType: "memory.attachment.ack.local", payloadJSON: payload, event: nil)]
        case .attachmentUnavailable(let unavailable):
            let marked = store.markAttachmentUnavailable(unavailable)
            let payload = OfficialJSONValue.object([
                "status": .string("unavailable"),
                "marked": .bool(marked),
                "transferID": unavailable.transferID.map { .string($0) } ?? .null,
                "attachmentID": unavailable.attachmentID.map { .string($0) } ?? .null,
                "reason": .string(unavailable.reason ?? ""),
                "local_equivalent": .bool(true),
                "note": .string("本地附件不可用标记，无官方附件服务")
            ])
            let data = (try? JSONEncoder().encode(payload)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
            return [LocalOutboundEvent(wireType: "memory.attachment.unavailable.ack.local", payloadJSON: data, event: nil)]
        case .historyRequest(let request):
            let pageSize = 50
            let pageIndex = max(0, request.pageIndex ?? 0)
            let offset = pageIndex * pageSize
            let sessionCandidate = request.sessionID?.trimmingCharacters(in: .whitespacesAndNewlines)
            let streamCandidate = request.stream?.trimmingCharacters(in: .whitespacesAndNewlines)
            let sessionID: String?
            if let sessionCandidate, !sessionCandidate.isEmpty {
                sessionID = sessionCandidate
            } else if let streamCandidate, !streamCandidate.isEmpty, streamCandidate.lowercased() != "main" {
                sessionID = streamCandidate
            } else {
                sessionID = nil
            }
            let page = store.historyPage(sessionID: sessionID, limit: pageSize, offset: offset)
            let encoder = JSONEncoder()
            let values: [OfficialJSONValue] = page.entries.map { entry in
                .object([
                    "id": .string(entry.id),
                    "session_id": .string(entry.sessionID),
                    "role": .string(entry.role),
                    "kind": .string(entry.kind),
                    "text": .string(entry.text),
                    "created_at": .number(entry.createdAt),
                    "metadata": .string(entry.metadata)
                ])
            }
            var payloadObject: [String: OfficialJSONValue] = [
                "entries": .array(values),
                "count": .number(Double(values.count)),
                "total": .number(Double(page.total)),
                "limit": .number(Double(page.limit)),
                "offset": .number(Double(page.offset)),
                "pageIndex": .number(Double(pageIndex)),
                "hasMore": .bool(page.hasMore),
                "nextPage": page.nextPage.map { .number(Double($0)) } ?? .null,
                "revision": .number(Double(page.revision)),
                "local_equivalent": .bool(true),
                "note": .string("本地 SQLite 历史等价，无官方历史同步服务")
            ]
            if let sessionID { payloadObject["session_id"] = .string(sessionID) }
            if let origin = request.originRevision { payloadObject["originRevision"] = .number(Double(origin)) }
            let payload = OfficialJSONValue.object(payloadObject)
            let data = (try? encoder.encode(payload)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
            return [LocalOutboundEvent(wireType: "memory.history.page.local", payloadJSON: data, event: nil)]
        case .memoryUpdate(let mutation):
            let result = store.ingestMemoryUpdate(mutation)
            return [LocalOutboundEvent(wireType: "memory.update.ack.local", payloadJSON: result.payloadJSONString(), event: nil)]
        case .memoryUpdateChunk(let chunk):
            let result = store.ingestMemoryUpdateChunk(chunk)
            return [LocalOutboundEvent(wireType: "memory.update.chunk.ack.local", payloadJSON: result.payloadJSONString(), event: nil)]
        case .tool(let tool):
            let result = toolDispatcher.handle(tool)
            return [LocalOutboundEvent(wireType: "tool.result.submit", payloadJSON: result.payloadJSONString(), event: nil)]
        default:
            return []
        }
    }

    public func cancelAttachment(transferID: String, reason: String = "本地取消") -> LocalOutboundEvent? {
        guard let event = store.cancelAttachmentTransfer(transferID: transferID, reason: reason) else { return nil }
        let data = (try? JSONEncoder().encode(event)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
        return LocalOutboundEvent(wireType: OfficialAppEventKind.attachmentUnavailable.wireName, payloadJSON: data, event: event)
    }
}
