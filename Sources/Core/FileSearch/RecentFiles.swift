/// Недавно открытые файлы проекта (⌘E): последний — первым, без повторов, не больше `capacity`.
public struct RecentFiles: Hashable, Sendable {
    public static let defaultCapacity = 50

    public private(set) var paths: [RepoPath]
    public let capacity: Int

    public init(paths: [RepoPath] = [], capacity: Int = RecentFiles.defaultCapacity) {
        self.capacity = max(capacity, 1)
        var seen = Set<RepoPath>()
        self.paths = Array(paths.filter { seen.insert($0).inserted }.prefix(self.capacity))
    }

    /// Файл открыт: переносится в начало списка.
    public mutating func record(_ path: RepoPath) {
        paths.removeAll { $0 == path }
        paths.insert(path, at: 0)
        if paths.count > capacity { paths.removeLast(paths.count - capacity) }
    }

    public func recording(_ path: RepoPath) -> RecentFiles {
        var copy = self
        copy.record(path)
        return copy
    }

    /// Убрать файлы, которых больше нет в проекте.
    public mutating func retain(existing: Set<RepoPath>) {
        paths.removeAll { !existing.contains($0) }
    }
}

/// Хранилище недавних файлов по проекту. Реализация — в Main (UserDefaults).
public protocol RecentFilesStoring: Sendable {
    func load(for project: RepositoryRoot) -> RecentFiles
    func save(_ files: RecentFiles, for project: RepositoryRoot)
}

/// Вариант использования «недавние файлы проекта»: открытый файл записывается первым и
/// сохраняется; файлы, которых больше нет в проекте, выбрасываются.
public final class RecentFilesTracker {
    public let root: RepositoryRoot
    public private(set) var files: RecentFiles
    private let store: any RecentFilesStoring

    public init(root: RepositoryRoot, store: any RecentFilesStoring) {
        self.root = root
        self.store = store
        files = store.load(for: root)
    }

    public var paths: [RepoPath] { files.paths }

    /// Файл открыт. Возвращает `true`, если список изменился.
    @discardableResult
    public func record(_ path: RepoPath) -> Bool {
        update(files.recording(path))
    }

    /// Оставить только файлы проекта. Возвращает `true`, если список изменился.
    @discardableResult
    public func retain(existing: Set<RepoPath>) -> Bool {
        var retained = files
        retained.retain(existing: existing)
        return update(retained)
    }

    private func update(_ new: RecentFiles) -> Bool {
        guard new != files else { return false }
        files = new
        store.save(new, for: root)
        return true
    }
}

/// Какой список ищет попап поиска файлов.
public enum FileSearchScope: Sendable {
    case recentFiles
    case projectFiles

    /// Режим недавних файлов (⌘E) — всегда недавние. В режиме всех файлов пустой запрос
    /// показывает недавние (как Go to File в JetBrains); если их нет — файлы проекта, а пока
    /// список проекта не прочитан, — пустой список недавних.
    public static func choose(
        recentFilesMode: Bool, query: String, hasRecentFiles: Bool, projectFilesLoaded: Bool
    ) -> FileSearchScope {
        if recentFilesMode { return .recentFiles }
        guard FileSearchIndex.normalize(query).isEmpty else { return .projectFiles }
        return hasRecentFiles || !projectFilesLoaded ? .recentFiles : .projectFiles
    }
}
