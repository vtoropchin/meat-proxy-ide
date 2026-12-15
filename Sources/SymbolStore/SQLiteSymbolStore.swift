import Core
import Foundation

/// Хранилище индекса символов на SQLite: реализует порт Core `SymbolIndexStoring`.
///
/// Два соединения к одному файлу (WAL): запись идёт на своей очереди, чтение — на своей, поэтому
/// навигация работает на частичном индексе во время индексации. Каждое соединение используется
/// только со своей последовательной очереди.
public final class SQLiteSymbolStore: SymbolIndexStoring, @unchecked Sendable {
    /// Версия схемы (`PRAGMA user_version`): другая — таблицы пересоздаются.
    static let schemaVersion = 1

    private let writer: SQLiteConnection
    private let reader: SQLiteConnection
    private let writeQueue = DispatchQueue(label: "symbolstore.write", qos: .utility)
    private let readQueue = DispatchQueue(label: "symbolstore.read", qos: .userInitiated)

    init(path: String) throws {
        writer = try SQLiteConnection(path: path, readOnly: false)
        do {
            try writer.execute("PRAGMA journal_mode = WAL")
            try writer.execute("PRAGMA synchronous = NORMAL")
            try writer.execute("PRAGMA cache_size = -2048")
            try writer.execute("PRAGMA foreign_keys = ON")
            try Self.prepareSchema(writer)
            reader = try SQLiteConnection(path: path, readOnly: false)
            try reader.execute("PRAGMA cache_size = -2048")
            try reader.execute("PRAGMA query_only = ON")
        } catch {
            writer.close()
            throw error
        }
    }

    /// Создать схему; чужая версия — удалить таблицы и создать заново (одна транзакция:
    /// параллельное открытие того же файла ждёт её).
    private static func prepareSchema(_ connection: SQLiteConnection) throws {
        try connection.execute("BEGIN IMMEDIATE")
        do {
            if try connection.pragmaInt("user_version") != schemaVersion {
                try connection.execute("DROP TABLE IF EXISTS symbols")
                try connection.execute("DROP TABLE IF EXISTS files")
            }
            try connection.execute("""
                CREATE TABLE IF NOT EXISTS files(
                    id INTEGER PRIMARY KEY,
                    path TEXT NOT NULL UNIQUE,
                    mtime REAL NOT NULL,
                    size INTEGER NOT NULL)
                """)
            try connection.execute("""
                CREATE TABLE IF NOT EXISTS symbols(
                    name TEXT NOT NULL,
                    kind TEXT NOT NULL,
                    role INTEGER NOT NULL,
                    file INTEGER NOT NULL REFERENCES files(id) ON DELETE CASCADE,
                    line INTEGER NOT NULL,
                    col INTEGER NOT NULL,
                    len INTEGER NOT NULL,
                    container TEXT,
                    scope_start INTEGER,
                    scope_end INTEGER)
                """)
            try connection.execute("CREATE INDEX IF NOT EXISTS symbols_name ON symbols(name, role)")
            try connection.execute("CREATE INDEX IF NOT EXISTS symbols_file ON symbols(file)")
            try connection.execute("PRAGMA user_version = \(schemaVersion)")
            try connection.execute("COMMIT")
        } catch {
            try? connection.execute("ROLLBACK")
            throw error
        }
    }

    // MARK: SymbolIndexStoring

    public func fingerprints() async throws -> [RepoPath: SourceFingerprint] {
        try await read { connection in
            var result: [RepoPath: SourceFingerprint] = [:]
            try connection.query("SELECT path, mtime, size FROM files", []) { row in
                result[RepoPath(row.text(0))] = SourceFingerprint(modified: row.double(1), size: row.int(2))
            }
            return result
        }
    }

    public func replace(_ updates: [SymbolFileUpdate]) async throws {
        try await write { connection in
            try connection.execute("BEGIN IMMEDIATE")
            do {
                for update in updates {
                    var id = 0
                    try connection.query(
                        """
                        INSERT INTO files(path, mtime, size) VALUES(?, ?, ?)
                        ON CONFLICT(path) DO UPDATE SET mtime = excluded.mtime, size = excluded.size
                        RETURNING id
                        """,
                        [.text(update.path.rawValue), .double(update.fingerprint.modified), .int(update.fingerprint.size)]
                    ) { id = $0.int(0) }
                    try connection.run("DELETE FROM symbols WHERE file = ?", [.int(id)])
                    for item in update.occurrences {
                        try connection.run(
                            """
                            INSERT INTO symbols(name, kind, role, file, line, col, len, container, scope_start, scope_end)
                            VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                            """,
                            [
                                .text(item.name), .text(item.kind.rawValue), .int(item.role == .definition ? 0 : 1),
                                .int(id), .int(item.line), .int(item.column), .int(item.length),
                                SQLiteValue(item.container), SQLiteValue(item.scopeLines?.lowerBound),
                                SQLiteValue(item.scopeLines?.upperBound),
                            ])
                    }
                }
                try connection.execute("COMMIT")
            } catch {
                try? connection.execute("ROLLBACK")
                throw error
            }
        }
    }

    public func remove(_ paths: [RepoPath]) async throws {
        try await write { connection in
            try connection.execute("BEGIN IMMEDIATE")
            do {
                for path in paths {
                    try connection.run("DELETE FROM files WHERE path = ?", [.text(path.rawValue)])
                }
                try connection.execute("COMMIT")
            } catch {
                try? connection.execute("ROLLBACK")
                throw error
            }
        }
    }

    public func removeAll() async throws {
        try await write { connection in
            try connection.execute("BEGIN IMMEDIATE")
            do {
                try connection.execute("DELETE FROM symbols")
                try connection.execute("DELETE FROM files")
                try connection.execute("COMMIT")
            } catch {
                try? connection.execute("ROLLBACK")
                throw error
            }
        }
    }

    public func definitions(named name: String, kinds: Set<SymbolKind>?) async throws -> [SymbolOccurrence] {
        try await named(name, role: 0, kinds: kinds)
    }

    public func references(named name: String, kinds: Set<SymbolKind>?) async throws -> [SymbolOccurrence] {
        try await named(name, role: 1, kinds: kinds)
    }

    private func named(_ name: String, role: Int, kinds: Set<SymbolKind>?) async throws -> [SymbolOccurrence] {
        if let kinds, kinds.isEmpty { return [] }
        let sortedKinds = (kinds ?? []).map(\.rawValue).sorted()
        return try await read { connection in
            var sql = Self.select + " WHERE s.name = ? AND s.role = ? AND s.scope_start IS NULL"
            var bindings: [SQLiteValue] = [.text(name), .int(role)]
            if kinds != nil {
                sql += " AND s.kind IN (\(Array(repeating: "?", count: sortedKinds.count).joined(separator: ",")))"
                bindings += sortedKinds.map(SQLiteValue.text)
            }
            sql += " ORDER BY f.path, s.line, s.col"
            return try Self.collect(connection, sql, bindings)
        }
    }

    public func searchDefinitions(matching query: String, limit: Int) async throws -> [SymbolOccurrence] {
        guard limit > 0 else { return [] }
        let letters = query.filter { $0 != " " }
        return try await read { connection in
            var sql = Self.select + " WHERE s.role = 0 AND s.scope_start IS NULL"
            var bindings: [SQLiteValue] = []
            var order = " ORDER BY length(s.name), s.name, f.path, s.line, s.col"
            if !letters.isEmpty {
                // Подпоследовательность без регистра (LIKE: ASCII без регистра); порядок обязателен:
                // точное совпадение, префикс, остальные — внутри групп короче имя раньше.
                let subsequence = "%" + letters.map { Self.escapeLike(String($0)) }.joined(separator: "%") + "%"
                sql += " AND s.name LIKE ? ESCAPE '\\'"
                bindings.append(.text(subsequence))
                let prefix = Self.escapeLike(letters) + "%"
                order = """
                     ORDER BY CASE WHEN s.name = ? COLLATE NOCASE THEN 0
                                   WHEN s.name LIKE ? ESCAPE '\\' THEN 1 ELSE 2 END,
                              length(s.name), s.name, f.path, s.line, s.col
                    """
                bindings += [.text(letters), .text(prefix)]
            }
            sql += order + " LIMIT ?"
            bindings.append(.int(limit))
            return try Self.collect(connection, sql, bindings)
        }
    }

    public func occurrences(in path: RepoPath) async throws -> [SymbolOccurrence] {
        try await read { connection in
            try Self.collect(
                connection, Self.select + " WHERE f.path = ? ORDER BY s.line, s.col, s.role", [.text(path.rawValue)])
        }
    }

    public func close() async {
        // Очередь записи освобождается последней: незавершённая пачка дописывается.
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            writeQueue.async {
                self.writer.close()
                self.readQueue.async {
                    self.reader.close()
                    continuation.resume()
                }
            }
        }
    }

    // MARK: Внутреннее

    private static let select = """
        SELECT s.name, s.kind, s.role, f.path, s.line, s.col, s.len, s.container, s.scope_start, s.scope_end
        FROM symbols s JOIN files f ON f.id = s.file
        """

    private static func collect(_ connection: SQLiteConnection, _ sql: String, _ bindings: [SQLiteValue]) throws
        -> [SymbolOccurrence]
    {
        var result: [SymbolOccurrence] = []
        try connection.query(sql, bindings) { row in
            guard let kind = SymbolKind(rawValue: row.text(1)) else { return }
            var scope: ClosedRange<Int>?
            if let start = row.optionalInt(8), let end = row.optionalInt(9), start <= end { scope = start ... end }
            result.append(SymbolOccurrence(
                name: row.text(0), kind: kind, role: row.int(2) == 0 ? .definition : .reference,
                path: RepoPath(row.text(3)), line: row.int(4), column: row.int(5), length: row.int(6),
                container: row.optionalText(7), scopeLines: scope))
        }
        return result
    }

    private static func escapeLike(_ text: String) -> String {
        var result = ""
        for character in text {
            if character == "%" || character == "_" || character == "\\" { result.append("\\") }
            result.append(character)
        }
        return result
    }

    private func read<T: Sendable>(_ work: @escaping @Sendable (SQLiteConnection) throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            readQueue.async {
                continuation.resume(with: Result { try work(self.reader) })
            }
        }
    }

    private func write(_ work: @escaping @Sendable (SQLiteConnection) throws -> Void) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            writeQueue.async {
                continuation.resume(with: Result { try work(self.writer) })
            }
        }
    }
}
