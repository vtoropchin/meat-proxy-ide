import Observation

/// Список файлов одного набора изменений (коммит в Git log, коммит или вся ветка в окне Push,
/// PR/MR в панели Pull Requests):
/// дерево каталогов или плоский список, выбранный файл и каталог, свёрнутые каталоги, стрелки ←/→
/// и соседи для F7 / ⇧F7. Режим показа общий для всех окон (`CommitFileListViewModeModel`).
/// Откуда берутся файлы, решает владелец: он вызывает `beginLoading` и `setFiles`.
@MainActor
@Observable
public final class CommitFileListState {
    /// Режим списка файлов (дерево или плоский), общий для всех окон.
    public let mode: CommitFileListViewModeModel
    /// Файлы набора; `nil`, пока читаются.
    public private(set) var files: [CommitFile]?
    /// Дерево файлов; пусто, пока файлы читаются.
    public private(set) var tree: [CommitFileTree.Node] = []
    /// Свёрнутые каталоги дерева; у другого набора все каталоги раскрыты.
    public private(set) var collapsedDirectories: Set<String> = []
    /// Выбранный файл (его дифф открыт или будет открыт); сбрасывается сменой набора.
    public private(set) var selectedFile: RepoPath?
    /// Каталог, выделенный в дереве; выбранный файл при этом не меняется.
    private var selectedDirectory: String?

    public init(mode: CommitFileListViewModeModel) {
        self.mode = mode
        mode.observeChanges(by: self) { [weak self] in self?.modeChanged() }
    }

    /// Файлы набора читаются. `resetSelection` — набор другой: выбор и свёрнутые каталоги сбрасываются.
    public func beginLoading(resetSelection: Bool) {
        if resetSelection {
            selectedFile = nil
            selectedDirectory = nil
            collapsedDirectories = []
        }
        files = nil
        tree = []
    }

    public func setFiles(_ files: [CommitFile]) {
        self.files = files
        tree = CommitFileTree.build(files)
    }

    /// Отметить выбранный файл (список файлов, переход F7 / ⇧F7).
    public func selectFile(_ path: RepoPath?) {
        selectedFile = path
        selectedDirectory = nil
    }

    /// Строки списка файлов в текущем режиме, сверху вниз; пусто, пока файлы не прочитаны.
    public var rows: [CommitFileRow] {
        switch mode.mode {
        case .list: (files ?? []).map { CommitFileRow(kind: .file($0)) }
        case .tree: CommitFileTree.rows(tree, collapsed: collapsedDirectories)
        }
    }

    /// Выделенная строка: в дереве — выделенный каталог, иначе выбранный файл.
    public var selectedRow: CommitFileRow.ID? {
        if mode.mode == .tree, let selectedDirectory { return .directory(selectedDirectory) }
        return selectedFile.map(CommitFileRow.ID.file)
    }

    /// Выбор строки списком. Возвращает файл, дифф которого нужно открыть; у каталога — `nil`.
    @discardableResult
    public func selectRow(_ row: CommitFileRow.ID?) -> RepoPath? {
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
    /// список — как выбор строки.
    public func handleTreeArrow(_ direction: TreeArrowDirection) -> FileTreeArrowOutcome? {
        guard mode.mode == .tree else { return nil }
        let rows = rows
        guard let index = rows.firstIndex(where: { $0.id == selectedRow }) else { return nil }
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

    /// Сосед файла `path` в порядке показа; `nil` — край списка или файлы не прочитаны.
    public func neighbor(of path: RepoPath, direction: DiffStepDirection) -> RepoPath? {
        guard let files else { return nil }
        switch mode.mode {
        case .list: return DiffFileStepping.neighbor(of: path, in: files.map(\.path), direction: direction)
        case .tree:
            return CommitFileTree.neighbor(of: path, in: tree, collapsed: collapsedDirectories, direction: direction)
        }
    }

    /// Режим сменился — в этом окне или в другом: выбранный файл сохраняется и в дереве виден.
    private func modeChanged() {
        selectedDirectory = nil
        guard mode.mode == .tree, let selectedFile else { return }
        collapsedDirectories = collapsedDirectories.filter { !selectedFile.rawValue.hasPrefix($0 + "/") }
    }
}
