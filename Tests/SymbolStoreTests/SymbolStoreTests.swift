import Core
import Foundation
import SQLite3
import Testing
@testable import SymbolStore

/// Хранилище на настоящем SQLite во временном каталоге (D5, D14).
@Suite struct SymbolStoreTests {
    private func makeOpener() throws -> (SymbolStoreOpener, URL) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("symbolstore-\(UUID().uuidString)", isDirectory: true)
        return (SymbolStoreOpener(directory: directory), directory)
    }

    private let root = RepositoryRoot(path: "/tmp/project")

    private func occurrence(
        _ name: String, _ kind: SymbolKind = .function, _ role: SymbolRole = .definition, path: String = "a.php",
        line: Int = 1, column: Int = 0, container: String? = nil, scope: ClosedRange<Int>? = nil
    ) -> SymbolOccurrence {
        SymbolOccurrence(
            name: name, kind: kind, role: role, path: RepoPath(path), line: line, column: column, container: container,
            scopeLines: scope)
    }

    private func update(_ path: String, _ items: [SymbolOccurrence], modified: Double = 1, size: Int = 10) -> SymbolFileUpdate {
        SymbolFileUpdate(path: RepoPath(path), fingerprint: SourceFingerprint(modified: modified, size: size), occurrences: items)
    }

    @Test func storesFingerprintsAndOccurrences() async throws {
        let (opener, directory) = try makeOpener()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try await opener.openStore(for: root)
        let items = [
            occurrence("User", .class, line: 3, column: 6, container: "App"),
            occurrence("User", .class, .reference, line: 9, column: 4),
            occurrence("x", .variable, .definition, line: 5, column: 8, scope: 4 ... 7),
        ]
        try await store.replace([update("a.php", items, modified: 12.5, size: 99), update("empty.php", [])])
        #expect(try await store.fingerprints() == [
            "a.php": SourceFingerprint(modified: 12.5, size: 99), "empty.php": SourceFingerprint(modified: 1, size: 10),
        ])
        #expect(try await store.occurrences(in: "a.php") == items.sorted { ($0.line, $0.column) < ($1.line, $1.column) })
        #expect(try await store.occurrences(in: "empty.php").isEmpty)
        await store.close()
    }

    @Test func replaceSwapsFileContents() async throws {
        let (opener, directory) = try makeOpener()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try await opener.openStore(for: root)
        try await store.replace([update("a.php", [occurrence("old"), occurrence("keep")], modified: 1)])
        try await store.replace([update("a.php", [occurrence("new"), occurrence("keep")], modified: 2, size: 5)])
        #expect(try await store.definitions(named: "old", kinds: nil).isEmpty)
        #expect(try await store.definitions(named: "new", kinds: nil).count == 1)
        #expect(try await store.definitions(named: "keep", kinds: nil).count == 1)
        #expect(try await store.fingerprints()["a.php"] == SourceFingerprint(modified: 2, size: 5))
        await store.close()
    }

    @Test func removesFilesAndEverything() async throws {
        let (opener, directory) = try makeOpener()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try await opener.openStore(for: root)
        try await store.replace([update("a.php", [occurrence("f")]), update("b.php", [occurrence("f", path: "b.php")])])
        try await store.remove(["a.php", "missing.php"])
        #expect(try await store.definitions(named: "f", kinds: nil).map(\.path) == ["b.php"])
        #expect(try await store.fingerprints().keys.sorted() == ["b.php"])
        try await store.removeAll()
        #expect(try await store.fingerprints().isEmpty)
        #expect(try await store.definitions(named: "f", kinds: nil).isEmpty)
        await store.close()
    }

    @Test func definitionsAndReferencesFilterByKind() async throws {
        let (opener, directory) = try makeOpener()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try await opener.openStore(for: root)
        try await store.replace([update("a.php", [
            occurrence("run", .function, line: 1), occurrence("run", .method, line: 5, container: "C"),
            occurrence("run", .class, line: 9), occurrence("run", .function, .reference, line: 12),
            occurrence("run", .class, .reference, line: 13),
            occurrence("run", .variable, .definition, line: 14, scope: 13 ... 15),
            occurrence("run", .variable, .reference, line: 15, scope: 13 ... 15),
        ])])
        #expect(try await store.definitions(named: "run", kinds: nil).map(\.line) == [1, 5, 9])
        #expect(try await store.definitions(named: "run", kinds: [.function, .method]).map(\.line) == [1, 5])
        #expect(try await store.definitions(named: "run", kinds: []).isEmpty)
        #expect(try await store.references(named: "run", kinds: nil).map(\.line) == [12, 13])
        #expect(try await store.references(named: "run", kinds: [.class]).map(\.line) == [13])
        // Локальные переменные не возвращаются глобальными запросами, но есть в occurrences(in:).
        #expect(try await store.occurrences(in: "a.php").contains { $0.kind == .variable && $0.scopeLines == 13 ... 15 })
        #expect(try await store.definitions(named: "run", kinds: [.variable]).isEmpty)
        #expect(try await store.definitions(named: "run", kinds: nil).first?.container == nil)
        #expect(try await store.definitions(named: "run", kinds: [.method]).first?.container == "C")
        await store.close()
    }

    @Test func searchOrdersExactThenPrefixThenRest() async throws {
        let (opener, directory) = try makeOpener()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try await opener.openStore(for: root)
        let names = ["userRepository", "User", "buildUser", "usr", "UserList", "u_s_e_r", "other"]
        try await store.replace([update("a.php", names.enumerated().map { occurrence($1, .class, line: $0 + 1) })])
        try await store.replace([update("local.php", [occurrence("user", .variable, scope: 1 ... 2)])])
        let found = try await store.searchDefinitions(matching: "user", limit: 50).map(\.name)
        // Точное (без регистра) → префикс (короче раньше) → остальные подпоследовательности (короче раньше).
        #expect(found == ["User", "UserList", "userRepository", "u_s_e_r", "buildUser"])
        // Лимит обрезает хвост, лучшие остаются.
        #expect(try await store.searchDefinitions(matching: "user", limit: 2).map(\.name) == ["User", "UserList"])
        // Подпоследовательность: u…s…r.
        #expect(try await store.searchDefinitions(matching: "usr", limit: 50).map(\.name).first == "usr")
        // Пустой запрос — первые limit, короткие раньше; локальные не попадают.
        let all = try await store.searchDefinitions(matching: "", limit: 3).map(\.name)
        #expect(all.count == 3 && all.first == "usr")
        #expect(try await store.searchDefinitions(matching: "", limit: 100).count == names.count)
        #expect(try await store.searchDefinitions(matching: "zzz", limit: 5).isEmpty)
        #expect(try await store.searchDefinitions(matching: "u", limit: 0).isEmpty)
        await store.close()
    }

    @Test func searchTreatsWildcardsLiterally() async throws {
        let (opener, directory) = try makeOpener()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try await opener.openStore(for: root)
        try await store.replace([update("a.php", [occurrence("a_b"), occurrence("axb"), occurrence("100%")])])
        #expect(try await store.searchDefinitions(matching: "a_b", limit: 10).map(\.name) == ["a_b"])
        #expect(try await store.searchDefinitions(matching: "%", limit: 10).map(\.name) == ["100%"])
        await store.close()
    }

    @Test func persistsAcrossReopenAndKeysByRoot() async throws {
        let (opener, directory) = try makeOpener()
        defer { try? FileManager.default.removeItem(at: directory) }
        let first = try await opener.openStore(for: root)
        try await first.replace([update("a.php", [occurrence("f")])])
        await first.close()
        let again = try await opener.openStore(for: root)
        #expect(try await again.definitions(named: "f", kinds: nil).count == 1)
        await again.close()
        let other = try await opener.openStore(for: RepositoryRoot(path: "/tmp/other"))
        #expect(try await other.fingerprints().isEmpty)
        await other.close()
        #expect(opener.fileURL(for: root) != opener.fileURL(for: RepositoryRoot(path: "/tmp/other")))
        #expect(opener.fileURL(for: root).lastPathComponent.count == 64 + ".sqlite".count)
        #expect(FileManager.default.fileExists(atPath: opener.fileURL(for: root).path))
    }

    @Test func recreatesWhenSchemaVersionDiffers() async throws {
        let (opener, directory) = try makeOpener()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try await opener.openStore(for: root)
        try await store.replace([update("a.php", [occurrence("f")])])
        await store.close()
        var db: OpaquePointer?
        #expect(sqlite3_open(opener.fileURL(for: root).path, &db) == SQLITE_OK)
        #expect(sqlite3_exec(db, "PRAGMA user_version = 999", nil, nil, nil) == SQLITE_OK)
        sqlite3_close(db)
        let reopened = try await opener.openStore(for: root)
        #expect(try await reopened.fingerprints().isEmpty)
        try await reopened.replace([update("b.php", [occurrence("g", path: "b.php")])])
        #expect(try await reopened.definitions(named: "g", kinds: nil).count == 1)
        await reopened.close()
        // После пересоздания версия снова текущая: данные сохраняются.
        let third = try await opener.openStore(for: root)
        #expect(try await third.definitions(named: "g", kinds: nil).count == 1)
        await third.close()
    }

    @Test func reopensWhileThePreviousStoreIsClosing() async throws {
        let (opener, directory) = try makeOpener()
        defer { try? FileManager.default.removeItem(at: directory) }
        let old = try await opener.openStore(for: root)
        try await old.replace([update("a.php", [occurrence("f")])])
        async let closing: Void = old.close()
        let fresh = try await opener.openStore(for: root)
        await closing
        #expect(try await fresh.definitions(named: "f", kinds: nil).count == 1)
        try await fresh.replace([update("b.php", [occurrence("h", path: "b.php")])])
        #expect(try await fresh.fingerprints().count == 2)
        await fresh.close()
    }

    @Test func readsDuringWrites() async throws {
        let (opener, directory) = try makeOpener()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try await opener.openStore(for: root)
        let batches = (0 ..< 20).map { batch in
            (0 ..< 50).map { file in update("f\(batch)_\(file).php", [occurrence("sym\(file)", path: "f\(batch)_\(file).php")]) }
        }
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask { for batch in batches { try await store.replace(batch) } }
            group.addTask { for _ in 0 ..< 50 { _ = try await store.definitions(named: "sym1", kinds: nil) } }
            try await group.waitForAll()
        }
        #expect(try await store.definitions(named: "sym1", kinds: nil).count == 20)
        #expect(try await store.fingerprints().count == 1000)
        await store.close()
    }

    @Test func largeBatchKeepsPositionsAndUnicode() async throws {
        let (opener, directory) = try makeOpener()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try await opener.openStore(for: root)
        let item = SymbolOccurrence(
            name: "Привет😀", kind: .class, role: .definition, path: "ü/é.php", line: 42, column: 7, length: 8, container: "Ns")
        try await store.replace([update("ü/é.php", [item])])
        #expect(try await store.definitions(named: "Привет😀", kinds: nil) == [item])
        await store.close()
    }
}
