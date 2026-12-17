import Core
import Observation

/// Состояние попапа поиска файлов одного окна проекта (⇧⇧ / ⇧⌘O — все файлы, ⌘E — недавние).
///
/// Список файлов берётся у `ProjectFileListing` при каждом показе (git ls-files, без индексатора);
/// пока он читается, поиск идёт по прежнему списку. Сам поиск — вне главного потока; каждый
/// следующий символ уточняет прошлый результат. Пустой запрос в режиме всех файлов показывает
/// недавние файлы, как Go to File в JetBrains.
@MainActor
@Observable
public final class FileSearchModel {
    public enum Mode: Sendable {
        /// Все файлы проекта (⇧⇧, ⇧⌘O).
        case files
        /// Недавно открытые файлы (⌘E).
        case recentFiles
    }

    public var mode: Mode = .files {
        didSet { if mode != oldValue { restartSearch() } }
    }
    public var query = "" {
        didSet { if query != oldValue { scheduleSearch() } }
    }
    public private(set) var matches: [FileMatch] = []
    /// Сколько файлов подходит всего (в списке — не больше `limit`).
    public private(set) var totalCount = 0
    /// Индекс выбранной строки в `matches`.
    public var selection = 0
    public private(set) var isLoading = false
    public private(set) var loadError: String?
    /// Показываются недавние файлы (пустой запрос или режим ⌘E).
    public private(set) var showsRecentFiles = false

    public let root: RepositoryRoot
    public let limit: Int
    @ObservationIgnored private let listing: any ProjectFileListing
    @ObservationIgnored private let recent: RecentFilesTracker
    @ObservationIgnored private var projectIndex: FileSearchIndex?
    @ObservationIgnored private var recentIndex: FileSearchIndex
    @ObservationIgnored private var lastResult: FileSearchResult?
    @ObservationIgnored private var searchTask: Task<Void, Never>?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var reloadGeneration = 0

    public init(root: RepositoryRoot, listing: any ProjectFileListing, store: any RecentFilesStoring, limit: Int = 200) {
        self.root = root
        self.listing = listing
        self.limit = limit
        recent = RecentFilesTracker(root: root, store: store)
        recentIndex = FileSearchIndex(paths: recent.paths)
    }

    public var title: String {
        mode == .files ? String(localized: "Files", table: "UIWorkspace", comment: "File search mode title") : String(localized: "Recent Files", table: "UIWorkspace", comment: "File search mode title")
    }

    public var selectedMatch: FileMatch? {
        matches.indices.contains(selection) ? matches[selection] : nil
    }

    public var recentFiles: [RepoPath] { recent.paths }

    /// Перечитать список файлов проекта и повторить поиск. Результат применяется, только если
    /// за время чтения не началось более новое чтение (быстрое закрытие и повторный показ).
    public func reload() async {
        reloadGeneration += 1
        let current = reloadGeneration
        isLoading = true
        let outcome: Result<FileSearchIndex, any Error>
        do {
            let paths = try await listing.projectFiles()
            let index = await Task.detached(priority: .userInitiated) { FileSearchIndex(paths: paths) }.value
            outcome = .success(index)
        } catch {
            outcome = .failure(error)
        }
        guard current == reloadGeneration else { return }
        isLoading = false
        switch outcome {
        case .success(let index):
            projectIndex = index
            loadError = nil
            if recent.retain(existing: Set(index.paths)) { recentChanged() }
        case .failure(is CancellationError):
            return
        case .failure(let error):
            loadError = String(localized: "Cannot list project files: \(String(describing: error))", table: "UIWorkspace", comment: "File search error; %@ is the error")
        }
        restartSearch()
        await waitForSearch()
    }

    /// Дождаться текущего поиска (тесты, смена режима).
    public func waitForSearch() async {
        await searchTask?.value
    }

    public func moveSelection(by delta: Int) {
        guard !matches.isEmpty else { return }
        selection = min(max(selection + delta, 0), matches.count - 1)
    }

    /// Открыть файл: он становится первым в недавних. Возвращает открытый путь.
    @discardableResult
    public func open(_ match: FileMatch? = nil) -> RepoPath? {
        guard let path = (match ?? selectedMatch)?.path else { return nil }
        if recent.record(path) { recentChanged() }
        return path
    }

    // MARK: Поиск

    private func recentChanged() {
        recentIndex = FileSearchIndex(paths: recent.paths)
        if showsRecentFiles || mode == .recentFiles { restartSearch() }
    }

    /// Новый запрос с нуля: уточнять прошлый результат нельзя (другой индекс или режим).
    private func restartSearch() {
        lastResult = nil
        scheduleSearch()
    }

    private func scheduleSearch() {
        generation += 1
        let current = generation
        let query = query
        let scope = FileSearchScope.choose(
            recentFilesMode: mode == .recentFiles, query: query, hasRecentFiles: !recent.paths.isEmpty,
            projectFilesLoaded: projectIndex != nil)
        let useRecent = scope == .recentFiles
        guard let index = useRecent ? recentIndex : projectIndex else {
            searchTask?.cancel()
            apply(nil, recent: false)
            return
        }
        let previous = lastResult
        let limit = limit
        let earlier = searchTask
        searchTask = Task { [weak self] in
            // Поиски идут по очереди: уточнение опирается на результат предыдущего символа.
            await earlier?.value
            guard let self, current == self.generation else { return }
            let result = await Task.detached(priority: .userInitiated) {
                index.search(query, limit: limit, refining: previous)
            }.value
            guard current == self.generation else { return }
            self.lastResult = result
            self.apply(result, recent: useRecent)
        }
    }

    private func apply(_ result: FileSearchResult?, recent: Bool) {
        matches = result?.matches ?? []
        totalCount = result?.totalCount ?? 0
        showsRecentFiles = recent
        selection = 0
    }
}
