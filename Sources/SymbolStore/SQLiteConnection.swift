import Foundation
import SQLite3

/// Ошибка SQLite: код результата и сообщение библиотеки.
public struct SymbolStoreError: Error, CustomStringConvertible, Sendable {
    public let code: Int32
    public let message: String

    public var description: String { "SQLite error \(code): \(message)" }
}

private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// Тонкая обёртка над C API SQLite: одно соединение, кэш подготовленных запросов.
/// Не потокобезопасна: каждое соединение используется только с одной последовательной очереди
/// (`SQLiteStore`).
final class SQLiteConnection: @unchecked Sendable {
    private var db: OpaquePointer?
    private var statements: [String: OpaquePointer] = [:]

    init(path: String, readOnly: Bool) throws {
        let flags = (readOnly ? SQLITE_OPEN_READONLY : (SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE)) | SQLITE_OPEN_FULLMUTEX
        var handle: OpaquePointer?
        let code = sqlite3_open_v2(path, &handle, flags, nil)
        db = handle
        guard code == SQLITE_OK else {
            let error = SymbolStoreError(code: code, message: handle.map { String(cString: sqlite3_errmsg($0)) } ?? "open failed")
            sqlite3_close(handle)
            db = nil
            throw error
        }
        sqlite3_busy_timeout(handle, 10_000)
    }

    deinit { close() }

    func close() {
        for statement in statements.values { sqlite3_finalize(statement) }
        statements = [:]
        if let db { sqlite3_close(db) }
        db = nil
    }

    var isClosed: Bool { db == nil }

    func execute(_ sql: String) throws {
        guard let db else { throw SymbolStoreError(code: SQLITE_MISUSE, message: "closed") }
        var message: UnsafeMutablePointer<CChar>?
        let code = sqlite3_exec(db, sql, nil, nil, &message)
        defer { sqlite3_free(message) }
        guard code == SQLITE_OK else {
            throw SymbolStoreError(code: code, message: message.map { String(cString: $0) } ?? "exec failed")
        }
    }

    /// Значение `PRAGMA name` (целое).
    func pragmaInt(_ name: String) throws -> Int {
        var result = 0
        try query("PRAGMA \(name)", []) { row in result = row.int(0) }
        return result
    }

    /// Выполнить запрос без результата.
    func run(_ sql: String, _ bindings: [SQLiteValue]) throws {
        try query(sql, bindings) { _ in }
    }

    /// Выполнить запрос и передать каждую строку обработчику. Запрос кэшируется по тексту.
    func query(_ sql: String, _ bindings: [SQLiteValue], row handler: (SQLiteRow) throws -> Void) throws {
        let statement = try prepared(sql)
        defer {
            sqlite3_reset(statement)
            sqlite3_clear_bindings(statement)
        }
        for (index, value) in bindings.enumerated() {
            let position = Int32(index + 1)
            switch value {
            case .null: sqlite3_bind_null(statement, position)
            case .int(let number): sqlite3_bind_int64(statement, position, Int64(number))
            case .double(let number): sqlite3_bind_double(statement, position, number)
            case .text(let string): sqlite3_bind_text(statement, position, string, -1, transient)
            }
        }
        while true {
            let code = sqlite3_step(statement)
            if code == SQLITE_ROW {
                try handler(SQLiteRow(statement: statement))
            } else if code == SQLITE_DONE {
                return
            } else {
                throw SymbolStoreError(code: code, message: db.map { String(cString: sqlite3_errmsg($0)) } ?? "step failed")
            }
        }
    }

    private func prepared(_ sql: String) throws -> OpaquePointer {
        if let statement = statements[sql] { return statement }
        guard let db else { throw SymbolStoreError(code: SQLITE_MISUSE, message: "closed") }
        var statement: OpaquePointer?
        let code = sqlite3_prepare_v2(db, sql, -1, &statement, nil)
        guard code == SQLITE_OK, let statement else {
            throw SymbolStoreError(code: code, message: String(cString: sqlite3_errmsg(db)))
        }
        statements[sql] = statement
        return statement
    }
}

enum SQLiteValue {
    case null
    case int(Int)
    case double(Double)
    case text(String)

    init(_ value: String?) { self = value.map(SQLiteValue.text) ?? .null }
    init(_ value: Int?) { self = value.map(SQLiteValue.int) ?? .null }
}

/// Текущая строка результата (действительна только внутри обработчика).
struct SQLiteRow {
    let statement: OpaquePointer

    func int(_ column: Int32) -> Int { Int(sqlite3_column_int64(statement, column)) }
    func double(_ column: Int32) -> Double { sqlite3_column_double(statement, column) }
    func text(_ column: Int32) -> String {
        sqlite3_column_text(statement, column).map { String(cString: $0) } ?? ""
    }
    func optionalText(_ column: Int32) -> String? {
        sqlite3_column_type(statement, column) == SQLITE_NULL ? nil : text(column)
    }
    func optionalInt(_ column: Int32) -> Int? {
        sqlite3_column_type(statement, column) == SQLITE_NULL ? nil : int(column)
    }
}
