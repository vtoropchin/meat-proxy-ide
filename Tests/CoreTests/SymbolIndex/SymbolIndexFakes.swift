@testable import Core
import Synchronization

/// Файловая система, список файлов и stat в одном фейке. Содержимое — строки вида
/// `def <kind> <name>` / `ref <kind> <name>`; локальные — `def variable x 3-9`.
final class FakeSources: ProjectFileListing, SourceFileStatting, TextFileAccess, Sendable {
    struct File: Sendable {
        var text: String
        var modified: Double
    }
    private let state = Mutex<[RepoPath: File]>([:])
    private let reads = Mutex(0)
    private let unreadable = Mutex<Set<RepoPath>>([])
    func setUnreadable(_ path: RepoPath, _ value: Bool) {
        unreadable.withLock { if value { $0.insert(path) } else { $0.remove(path) } }
    }

    var readCount: Int { reads.withLock { $0 } }

    func set(_ path: RepoPath, _ text: String, modified: Double = 1) {
        state.withLock { $0[path] = File(text: text, modified: modified) }
    }
    func remove(_ path: RepoPath) { state.withLock { $0[path] = nil } }

    func projectFiles() async throws -> [RepoPath] { state.withLock { $0.keys.sorted() } }

    func fingerprint(of path: RepoPath) async -> SourceFingerprint? {
        state.withLock { $0[path].map { SourceFingerprint(modified: $0.modified, size: $0.text.utf8.count) } }
    }

    func read(_ path: RepoPath, maxBytes: Int) async throws(EditorFileError) -> FileReadResult {
        reads.withLock { $0 += 1 }
        if unreadable.withLock({ $0.contains(path) }) { throw EditorFileError(kind: .permissionDenied, message: "denied") }
        guard let file = state.withLock({ $0[path] }) else {
            throw EditorFileError(kind: .notFound, message: "no file")
        }
        return .content(Array(file.text.utf8))
    }

    func write(_ bytes: [UInt8], to path: RepoPath) async throws(EditorFileError) {}
}

final class FakeExtractor: SymbolExtracting, Sendable {
    private let calls = Mutex(0)
    var callCount: Int { calls.withLock { $0 } }

    func supports(_ path: RepoPath) -> Bool { path.rawValue.hasSuffix(".fake") }

    func occurrences(in text: String, path: RepoPath) async -> [SymbolOccurrence] {
        calls.withLock { $0 += 1 }
        return Self.parse(text, path: path)
    }

    static func parse(_ text: String, path: RepoPath) -> [SymbolOccurrence] {
        var result: [SymbolOccurrence] = []
        for (index, line) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            let parts = line.split(separator: " ").map(String.init)
            guard parts.count >= 3, parts[0] == "def" || parts[0] == "ref", let kind = SymbolKind(rawValue: parts[1])
            else { continue }
            let name = parts[2]
            let column = line.range(of: name).map { line.distance(from: line.startIndex, to: $0.lowerBound) } ?? 0
            var scope: ClosedRange<Int>?
            var container: String?
            if parts.count > 3 {
                let bounds = parts[3].split(separator: "-").compactMap { Int($0) }
                if bounds.count == 2 { scope = bounds[0] ... bounds[1] } else { container = parts[3] }
            }
            result.append(
                SymbolOccurrence(
                    name: name, kind: kind, role: parts[0] == "def" ? .definition : .reference, path: path,
                    line: index + 1, column: column, container: container, scopeLines: scope))
        }
        return result
    }
}

actor FakeStore: SymbolIndexStoring, SymbolIndexStoreOpening {
    private var files: [RepoPath: SourceFingerprint] = [:]
    private var items: [RepoPath: [SymbolOccurrence]] = [:]
    private(set) var replaceBatches: [Int] = []
    private(set) var closed = false
    private(set) var opened = 0
    var failOpen = false
    var failReplace = false
    func setFailReplace(_ value: Bool) { failReplace = value }

    func openStore(for root: RepositoryRoot) async throws -> any SymbolIndexStoring {
        opened += 1
        if failOpen { throw EditorFileError(kind: .other, message: "boom") }
        return self
    }
    func setFailOpen(_ value: Bool) { failOpen = value }
    func fingerprints() async throws -> [RepoPath: SourceFingerprint] { files }
    func replace(_ updates: [SymbolFileUpdate]) async throws {
        if failReplace { throw EditorFileError(kind: .other, message: "disk full") }
        replaceBatches.append(updates.count)
        for update in updates {
            files[update.path] = update.fingerprint
            items[update.path] = update.occurrences
        }
    }
    func remove(_ paths: [RepoPath]) async throws {
        for path in paths { files[path] = nil; items[path] = nil }
    }
    func removeAll() async throws { files = [:]; items = [:] }
    private func all(_ role: SymbolRole, _ name: String, _ kinds: Set<SymbolKind>?) -> [SymbolOccurrence] {
        items.values.flatMap { $0 }.filter {
            $0.role == role && $0.name == name && !$0.isLocal && (kinds?.contains($0.kind) ?? true)
        }
    }
    func definitions(named name: String, kinds: Set<SymbolKind>?) async throws -> [SymbolOccurrence] {
        all(.definition, name, kinds)
    }
    func references(named name: String, kinds: Set<SymbolKind>?) async throws -> [SymbolOccurrence] {
        all(.reference, name, kinds)
    }
    func searchDefinitions(matching query: String, limit: Int) async throws -> [SymbolOccurrence] {
        let q = query.lowercased()
        let found = items.values.flatMap { $0 }.filter { item in
            guard item.role == .definition, !item.isLocal else { return false }
            var rest = item.name.lowercased()[...]
            for ch in q {
                guard let at = rest.firstIndex(of: ch) else { return false }
                rest = rest[rest.index(after: at)...]
            }
            return true
        }
        return Array(found.prefix(limit))
    }
    func occurrences(in path: RepoPath) async throws -> [SymbolOccurrence] { items[path] ?? [] }
    func close() async { closed = true }

    var indexedPaths: Set<RepoPath> { Set(files.keys) }
}

@MainActor
func makeIndex(
    _ sources: FakeSources, extractor: FakeExtractor = FakeExtractor(), store: FakeStore = FakeStore(),
    changes: @escaping @MainActor () -> AsyncStream<WorkspaceChange> = { AsyncStream { $0.finish() } }
) -> SymbolIndex {
    SymbolIndex(
        root: RepositoryRoot(path: "/r"), files: sources, stat: sources, reader: sources, extractor: extractor,
        store: store, changes: changes, sleep: { _ in })
}
