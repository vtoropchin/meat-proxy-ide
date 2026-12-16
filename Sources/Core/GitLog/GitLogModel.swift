import Observation

/// Файл, изменённый коммитом (относительно первого родителя).
public struct CommitFile: Equatable, Sendable, Identifiable {
    public var path: RepoPath
    /// Прежний путь переименованного или скопированного файла.
    public var oldPath: RepoPath?
    public var change: FileDiff.Change

    public init(path: RepoPath, oldPath: RepoPath? = nil, change: FileDiff.Change) {
        self.path = path
        self.oldPath = oldPath
        self.change = change
    }

    public var id: RepoPath { path }
}

/// Детали выбранного коммита: сам коммит и его файлы.
public struct CommitDetails: Equatable, Sendable {
    public var commit: Commit
    /// `nil`, пока файлы читаются.
    public var files: [CommitFile]?
    public var filesError: GitError?

    public init(commit: Commit, files: [CommitFile]? = nil, filesError: GitError? = nil) {
        self.commit = commit
        self.files = files
        self.filesError = filesError
    }
}

/// Действие над коммитом из лога.
public enum LogAction: Equatable, Sendable {
    /// Detached HEAD на коммите.
    case checkout
    case cherryPick
    case revert
}

/// Что сделала стрелка в дереве файлов коммита.
public enum FileTreeArrowOutcome: Equatable, Sendable {
    /// Выделение не меняется.
    case handled
    /// Выделить строку, как при выборе её в списке.
    case select(CommitFileRow.ID)
}

/// Модель панели Git log: история с графом, фильтр, выбранный коммит и его детали, действия.
///
/// История читается через `Repository.reader` (порт `HistoryReading`) вне главного потока;
/// граф раскладывается там же. Действия идут методами `Repository`, после них снимок
/// репозитория обновляется, и лог перечитывается при изменении ссылок, а также при смене HEAD
/// (фильтр HEAD; «все ветки» — при detached HEAD), см. `refsChanged()`.
@MainActor
@Observable
public final class GitLogModel {
    /// Предел чтения истории: дальше лог обрезается (линии к непрочитанным родителям уходят вниз).
    /// Бюджет памяти (docs/budget.md): коммит с текстом сообщения занимает ~1 КБ; на git/git
    /// (86 000 коммитов) лог целиком выводил окно за 150 МБ.
    public static let commitLimit = 50_000

    /// Прочитанная история в порядке `git log --topo-order`.
    public private(set) var commits: [Commit] = []
    /// Граф всей прочитанной истории; строка `i` — коммит `commits[i]`.
    public private(set) var graph = CommitGraph(rows: [])
    /// Индексы `commits`, прошедшие фильтр, — строки таблицы.
    public private(set) var visible: [Int] = []
    /// Ссылки по коммитам — метки в строках.
    public private(set) var refsByCommit: [ObjectID: [Ref]] = [:]
    public private(set) var isLoading = false
    public private(set) var loadError: GitError?
    /// Лог обрезан пределом `commitLimit`.
    public private(set) var isTruncated = false

    public private(set) var selection: ObjectID?
    public private(set) var details: CommitDetails?
    /// Выбранный файл коммита (его дифф открыт в центральной области); сбрасывается сменой коммита.
    /// Меняется списком файлов и переходом F7 / ⇧F7 на границе диффа.
    public private(set) var selectedFile: RepoPath?
    /// Режим списка файлов (дерево или плоский), общий для всех окон.
    public let fileListMode: CommitFileListViewModeModel
    /// Дерево файлов показанного коммита; пусто, пока файлы читаются.
    public private(set) var fileTree: [CommitFileTree.Node] = []
    /// Свёрнутые каталоги дерева; у другого коммита все каталоги раскрыты.
    public private(set) var collapsedDirectories: Set<String> = []
    /// Каталог, выделенный в дереве; открытый файл (`selectedFile`) при этом не меняется.
    private var selectedDirectory: String?
    /// Ошибка последнего действия; сбрасывается следующим действием.
    public private(set) var actionError: GitError?
    public private(set) var isPerformingAction = false

    /// Фильтр. Смена ветки перечитывает историю, автор и текст отбирают из прочитанной.
    public var filter = LogFilter() {
        didSet {
            guard filter != oldValue else { return }
            if filter.branch != oldValue.branch {
                startReload()
            } else {
                applyFilter()
            }
        }
    }

    /// Рисовать ли граф: при отборе по автору или тексту строки идут не подряд.
    public var showsGraph: Bool { !filter.narrowsCommits }

    /// Ветки для фильтра: локальные, затем remote.
    public var branches: [Ref] {
        repository.refs.filter { $0.kind == .localBranch } + repository.refs.filter { $0.kind == .remoteBranch }
    }

    /// Чтение диффа и содержимого для вьюера деталей.
    public var reader: any RepositoryReading { repository.reader }

    @ObservationIgnored private let repository: Repository
    @ObservationIgnored private let limit: Int
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var loading: Task<Void, Never>?
    @ObservationIgnored private var detailsGeneration = 0
    /// Ссылки, с которыми запрошена последняя загрузка (идущая или завершённая).
    @ObservationIgnored private var requestedRefs: [Ref]?
    /// HEAD, с которым запрошена последняя загрузка; важен для фильтра `.head` и для `.all` при detached HEAD.
    @ObservationIgnored private var requestedHead: HeadPosition?
    @ObservationIgnored private var detailsTask: Task<Void, Never>?
    @ObservationIgnored private var isObservingRefs = false
    @ObservationIgnored private var indexByID: [ObjectID: Int] = [:]

    public init(
        repository: Repository, limit: Int = GitLogModel.commitLimit,
        fileListMode: CommitFileListViewModeModel? = nil
    ) {
        self.repository = repository
        self.limit = limit
        self.fileListMode = fileListMode ?? CommitFileListViewModeModel()
        self.fileListMode.observeChanges(by: self) { [weak self] in self?.fileListModeChanged() }
    }

    /// Строка таблицы → коммит.
    public func commit(atRow row: Int) -> Commit { commits[visible[row]] }

    /// Строка графа для строки таблицы.
    public func graphRow(atRow row: Int) -> GraphRow { graph.rows[visible[row]] }

    /// Строка таблицы коммита (с учётом фильтра); `nil`, если коммит не показан.
    public func row(of id: ObjectID) -> Int? {
        guard let index = indexByID[id] else { return nil }
        return Self.binarySearch(visible, index)
    }

    /// Перечитать историю. Новая загрузка отменяет результат предыдущей.
    public func reload() async {
        await startReload().value
    }

    /// Ожидание текущей загрузки (смена ветки в фильтре запускает её сама).
    public func waitUntilLoaded() async {
        await loading?.value
    }

    /// Начать перечитывание, не дожидаясь его (вью при создании); ждать — `waitUntilLoaded()`.
    @discardableResult
    public func startReload() -> Task<Void, Never> {
        // Прежняя загрузка больше не нужна: отмена останавливает её git, а номер поколения,
        // увеличенный здесь же, не даёт её результату (в том числе отмене) попасть в модель.
        loading?.cancel()
        generation += 1
        let current = generation
        let refs = repository.refs
        requestedRefs = refs
        requestedHead = headPosition
        let query = LogQuery(revisions: filter.revisions, maxCount: limit + 1, topoOrder: true)
        isLoading = true
        let task = Task { await load(query, refs: refs, generation: current) }
        loading = task
        return task
    }

    private func load(_ query: LogQuery, refs: [Ref], generation current: Int) async {
        let result = await Self.load(query, limit: limit, reader: repository.reader)
        guard current == generation, let result else { return }
        isLoading = false
        switch result {
        case .success(let loaded):
            commits = loaded.commits
            graph = loaded.graph
            isTruncated = loaded.truncated
            indexByID = Dictionary(loaded.commits.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
            loadError = nil
        case .failure(let error):
            commits = []
            graph = CommitGraph(rows: [])
            isTruncated = false
            indexByID = [:]
            loadError = error
        }
        refsByCommit = Dictionary(grouping: refs, by: \.commit)
        applyFilter()
        // Выбранный коммит пропал из истории (другая ветка, reset) — выбор снимается.
        if let selection, indexByID[selection] == nil {
            select(nil)
        }
    }

    /// Следить за ссылками репозитория: после коммита, checkout, fetch лог перечитывается сам.
    public func startObservingRefs() {
        guard !isObservingRefs else { return }
        isObservingRefs = true
        observeRefs()
    }

    private func observeRefs() {
        withObservationTracking {
            _ = repository.refs
            _ = repository.status
        } onChange: { [weak self] in
            // onChange приходит до записи нового значения: читаем на следующем ходу.
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.observeRefs()
                await self.refsChanged()
            }
        }
    }

    /// Ссылки или HEAD могли измениться (новый коммит, checkout, fetch): перечитать, если ссылки
    /// отличаются от тех, с которыми лог читался, или сменился HEAD при фильтре `.head` либо при
    /// `.all` и detached HEAD. При фильтре по ветке HEAD не учитывается.
    public func refsChanged() async {
        guard requestedRefs != repository.refs || (requestedHead != headPosition && headAffectsLog)
        else { return }
        // Ветки фильтра больше нет (удалена, prune): показывается вся история.
        if case .branch(let branch) = filter.branch, !repository.refs.contains(where: { $0.fullName == branch }) {
            filter.branch = .all
            await waitUntilLoaded()
            return
        }
        await reload()
    }

    /// Входит ли HEAD в читаемую историю помимо ссылок: коммит и checkout в detached HEAD ссылок
    /// не меняют, а `git log --all` включает HEAD.
    private var headAffectsLog: Bool {
        switch filter.branch {
        case .head: true
        case .all: headPosition.name == nil
        case .branch: false
        }
    }

    /// Текущая ветка и коммит HEAD по последнему status (без upstream и изменений файлов).
    private struct HeadPosition: Equatable {
        var name: String?
        var commit: ObjectID?
    }

    private var headPosition: HeadPosition {
        HeadPosition(name: repository.status?.branch.name, commit: repository.status?.branch.head)
    }

    /// Выбрать коммит и прочитать его файлы.
    public func select(_ id: ObjectID?) {
        detailsGeneration += 1
        let current = detailsGeneration
        // Файлы прежнего коммита больше не нужны: отмена останавливает их git.
        detailsTask?.cancel()
        detailsTask = nil
        if selection != id {
            selectedFile = nil
            selectedDirectory = nil
            collapsedDirectories = []
        }
        selection = id
        fileTree = []
        guard let id, let index = indexByID[id] else {
            details = nil
            return
        }
        let commit = commits[index]
        details = CommitDetails(commit: commit)
        let reader = repository.reader
        detailsTask = Task {
            let result = await Self.loadFiles(of: id, reader: reader)
            guard current == self.detailsGeneration, let result else { return }
            switch result {
            case .success(let files):
                self.fileTree = CommitFileTree.build(files)
                self.details?.files = files
            case .failure(let error): self.details?.filesError = error
            }
        }
    }

    /// Отметить выбранный файл выбранного коммита (список файлов, переход F7 / ⇧F7).
    public func selectFile(_ path: RepoPath?) {
        selectedFile = path
        selectedDirectory = nil
    }

    /// Строки списка файлов в текущем режиме, сверху вниз; пусто, пока файлы не прочитаны.
    public var fileRows: [CommitFileRow] {
        switch fileListMode.mode {
        case .list: (details?.files ?? []).map { CommitFileRow(kind: .file($0)) }
        case .tree: CommitFileTree.rows(fileTree, collapsed: collapsedDirectories)
        }
    }

    /// Выделенная строка списка файлов: в дереве — выделенный каталог, иначе выбранный файл.
    public var selectedFileRow: CommitFileRow.ID? {
        if fileListMode.mode == .tree, let selectedDirectory { return .directory(selectedDirectory) }
        return selectedFile.map(CommitFileRow.ID.file)
    }

    /// Выбор строки списком. Возвращает файл, дифф которого нужно открыть; у каталога — `nil`.
    @discardableResult
    public func selectFileRow(_ row: CommitFileRow.ID?) -> RepoPath? {
        switch row {
        case .directory(let path):
            selectedDirectory = path
            return nil
        case .file(let path):
            selectFile(path)
            return path
        case nil:
            selectFile(nil)
            return nil
        }
    }

    /// Свернуть или раскрыть каталог дерева. Свёрнутый каталог, внутри которого выбранный файл
    /// или выделенный каталог, выделяется сам: выделение не остаётся на скрытой строке.
    public func setDirectory(_ path: String, expanded: Bool) {
        if expanded {
            collapsedDirectories.remove(path)
        } else {
            collapsedDirectories.insert(path)
            let inside = path + "/"
            if selectedFile?.rawValue.hasPrefix(inside) == true || selectedDirectory?.hasPrefix(inside) == true {
                selectedDirectory = path
            }
        }
    }

    public func toggleDirectory(_ path: String) {
        setDirectory(path, expanded: collapsedDirectories.contains(path))
    }

    /// ← / → в дереве файлов (`TreeArrowNavigation`); `nil` — плоский список или нет выделенной строки,
    /// клавиша не обработана. Свернуть и раскрыть модель делает сама, переход выделения выполняет
    /// список — как выбор строки, с открытием диффа файла.
    public func handleFileTreeArrow(_ direction: TreeArrowDirection) -> FileTreeArrowOutcome? {
        guard fileListMode.mode == .tree else { return nil }
        let rows = fileRows
        guard let index = rows.firstIndex(where: { $0.id == selectedFileRow }) else { return nil }
        let row = rows[index]
        var directory: (path: String, isExpanded: Bool)?
        if case .directory(let path, _, let isExpanded) = row.kind { directory = (path, isExpanded) }
        let child = index + 1 < rows.count && rows[index + 1].depth > row.depth ? rows[index + 1].id : nil
        let parent = rows[..<index].last { $0.depth < row.depth }?.id
        let action = TreeArrowNavigation.action(
            for: direction, isDirectory: directory != nil, isExpanded: directory?.isExpanded ?? false,
            hasChildren: child != nil, hasParent: parent != nil)
        switch action {
        case .expand, .collapse:
            if let directory { setDirectory(directory.path, expanded: action == .expand) }
        case .selectFirstChild:
            if let child { return .select(child) }
        case .selectParent:
            if let parent { return .select(parent) }
        case .selectNext:
            if index + 1 < rows.count { return .select(rows[index + 1].id) }
        case .nothing:
            break
        }
        return .handled
    }

    /// Переключить дерево и плоский список (во всех окнах).
    public func toggleFileListMode() {
        fileListMode.toggle()
    }

    /// Режим сменился — в этом окне или в другом: выбранный файл сохраняется и в дереве виден.
    private func fileListModeChanged() {
        selectedDirectory = nil
        guard fileListMode.mode == .tree, let selectedFile else { return }
        collapsedDirectories = collapsedDirectories.filter { !selectedFile.rawValue.hasPrefix($0 + "/") }
    }

    /// Сосед файла `path` в списке файлов коммита `commit` в порядке показа; `nil` — края списка,
    /// другой коммит или файлы не прочитаны.
    public func neighborFile(of path: RepoPath, in commit: ObjectID, direction: DiffStepDirection) -> RepoPath? {
        guard let details, details.commit.id == commit, let files = details.files else { return nil }
        switch fileListMode.mode {
        case .list: return DiffFileStepping.neighbor(of: path, in: files.map(\.path), direction: direction)
        case .tree:
            return CommitFileTree.neighbor(of: path, in: fileTree, collapsed: collapsedDirectories, direction: direction)
        }
    }

    /// Ожидание чтения файлов выбранного коммита.
    public func waitForDetails() async {
        await detailsTask?.value
    }

    /// Выполнить действие над коммитом. Ошибка остаётся в `actionError`.
    public func perform(_ action: LogAction, on commit: Commit) async {
        actionError = nil
        isPerformingAction = true
        defer { isPerformingAction = false }
        do {
            switch action {
            case .checkout: try await repository.checkout(.detached(commit.id.hex))
            case .cherryPick: try await repository.cherryPick(commit)
            case .revert: try await repository.revert(commit)
            }
        } catch let error as GitError {
            actionError = error
        } catch is CancellationError {
            return
        } catch {
            actionError = GitError(kind: .commandFailed, message: String(describing: error))
        }
        await refsChanged()
    }

    // MARK: - Внутреннее

    private func applyFilter() {
        if filter.narrowsCommits {
            let matches = filter.predicate()
            visible = commits.indices.filter { matches(commits[$0]) }
        } else {
            visible = Array(commits.indices)
        }
    }

    private struct Loaded: Sendable {
        var commits: [Commit]
        var graph: CommitGraph
        var truncated: Bool
    }

    @concurrent
    private nonisolated static func load(
        _ query: LogQuery, limit: Int, reader: any RepositoryReading
    ) async -> Result<Loaded, GitError>? {
        do {
            var commits = try await reader.log(query)
            let truncated = commits.count > limit
            if truncated { commits.removeLast(commits.count - limit) }
            try Task.checkCancellation()
            return .success(Loaded(commits: commits, graph: CommitGraph.layout(commits), truncated: truncated))
        } catch let error as GitError {
            return .failure(error)
        } catch is CancellationError {
            return nil
        } catch {
            return .failure(GitError(kind: .commandFailed, message: String(describing: error)))
        }
    }

    @concurrent
    private nonisolated static func loadFiles(
        of id: ObjectID, reader: any RepositoryReading
    ) async -> Result<[CommitFile], GitError>? {
        do {
            let diffs = try await reader.diff(.commit(id), paths: [], contextLines: 0)
            return .success(diffs.map { CommitFile(path: $0.path, oldPath: $0.newPath == nil || $0.oldPath == $0.newPath ? nil : $0.oldPath, change: $0.change) })
        } catch let error as GitError {
            return .failure(error)
        } catch is CancellationError {
            return nil
        } catch {
            return .failure(GitError(kind: .commandFailed, message: String(describing: error)))
        }
    }

    private static func binarySearch(_ sorted: [Int], _ value: Int) -> Int? {
        var low = 0
        var high = sorted.count
        while low < high {
            let mid = (low + high) / 2
            if sorted[mid] < value { low = mid + 1 } else { high = mid }
        }
        return low < sorted.count && sorted[low] == value ? low : nil
    }
}
