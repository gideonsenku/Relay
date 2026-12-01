//
//  SQLiteScriptStore.swift
//  RelayMac
//
//  Local mode's `$persistentStore`: every key BoxJS and the scripts keep, in one
//  SQLite file. Values are text, as in Surge; BoxJS's own data (subscriptions,
//  sessions, backups) lives here next to the scripts' cookies and tokens.
//
//  Foundation + SQLite only: Tools/ScriptRuntimeTests compiles it with swiftc.
//

import Foundation
import SQLite3

final class SQLiteScriptStore: ScriptStore, @unchecked Sendable {
    struct OpenError: Error, CustomStringConvertible {
        var description: String
    }

    let fileURL: URL
    private let lock = NSLock()
    private var db: OpaquePointer?
    private var readStatement: OpaquePointer?
    private var writeStatement: OpaquePointer?
    private var deleteStatement: OpaquePointer?

    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    init(fileURL: URL) throws {
        self.fileURL = fileURL
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard sqlite3_open_v2(fileURL.path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK else {
            let message = db.map { String(cString: sqlite3_errmsg($0)) } ?? "无法打开"
            sqlite3_close(db)
            throw OpenError(description: message)
        }
        try execute("""
            PRAGMA journal_mode = WAL;
            PRAGMA synchronous = NORMAL;
            CREATE TABLE IF NOT EXISTS kv (key TEXT PRIMARY KEY NOT NULL, value TEXT NOT NULL, updated REAL NOT NULL);
            """)
        readStatement = try prepare("SELECT value FROM kv WHERE key = ?")
        writeStatement = try prepare("INSERT INTO kv (key, value, updated) VALUES (?, ?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value, updated = excluded.updated")
        deleteStatement = try prepare("DELETE FROM kv WHERE key = ?")
    }

    deinit {
        [readStatement, writeStatement, deleteStatement].forEach { sqlite3_finalize($0) }
        sqlite3_close(db)
    }

    func read(_ key: String) -> String? {
        lock.withLock {
            guard let statement = readStatement else { return nil }
            defer { sqlite3_reset(statement) }
            sqlite3_bind_text(statement, 1, key, -1, Self.transient)
            guard sqlite3_step(statement) == SQLITE_ROW, let text = sqlite3_column_text(statement, 0) else { return nil }
            return String(cString: text)
        }
    }

    @discardableResult
    func write(_ value: String?, forKey key: String) -> Bool {
        lock.withLock {
            guard let statement = value == nil ? deleteStatement : writeStatement else { return false }
            defer { sqlite3_reset(statement) }
            sqlite3_bind_text(statement, 1, key, -1, Self.transient)
            if let value {
                sqlite3_bind_text(statement, 2, value, -1, Self.transient)
                sqlite3_bind_double(statement, 3, Date().timeIntervalSince1970)
            }
            return sqlite3_step(statement) == SQLITE_DONE
        }
    }

    /// How many keys there are and their total size, for the settings page.
    func summary() -> (keys: Int, bytes: Int) {
        lock.withLock {
            guard let statement = try? prepare("SELECT COUNT(*), COALESCE(SUM(LENGTH(CAST(value AS BLOB))), 0) FROM kv") else { return (0, 0) }
            defer { sqlite3_finalize(statement) }
            guard sqlite3_step(statement) == SQLITE_ROW else { return (0, 0) }
            return (Int(sqlite3_column_int64(statement, 0)), Int(sqlite3_column_int64(statement, 1)))
        }
    }

    private func execute(_ sql: String) throws {
        var message: UnsafeMutablePointer<CChar>?
        guard sqlite3_exec(db, sql, nil, nil, &message) == SQLITE_OK else {
            let text = message.map { String(cString: $0) } ?? "SQLite 出错"
            sqlite3_free(message)
            throw OpenError(description: text)
        }
    }

    private func prepare(_ sql: String) throws -> OpaquePointer? {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else {
            throw OpenError(description: String(cString: sqlite3_errmsg(db)))
        }
        return statement
    }
}
