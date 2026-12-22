import Observation

/// Список файлов одного набора изменений (панель коммита, коммит в Git log, коммит или вся ветка в
/// окне Push, PR/MR в панели Pull Requests): дерево каталогов или плоский список, у панели коммита —
/// по группам; выделение, свёрнутые группы и каталоги, стрелки ←/→ и соседи для F7 / ⇧F7.
/// Режим показа общий для всех окон (`CommitFileListViewModeModel`).
/// Откуда берутся файлы, решает владелец: он вызывает `beginLoading` и `setFiles` либо `setSections`.
@MainActor
@Observable
public final class CommitFileListState {
    /// Режим списка файлов (дерево или плоский), общий для всех окон.
    public let mode: CommitFileListViewModeModel
    /// Файлы набора; `nil`, пока читаются.
    public private(set) var files: [CommitFile]?
    /// Те же файлы по группам; у списка без групп — одна секция.
    public private(set) var sections: [CommitFileSection] = []
    /// Деревья секций; пусто, пока файлы читаются.
    private var trees: [[CommitFileTree.Node]] = []
    /// Свёрнутые группы и каталоги; у другого набора всё раскрыто.
    private var collapsed: Set<CommitFileRow.ID> = []
    /// Выбранный файл (его дифф открыт или будет открыт); сбрасывается сменой набора.
    public private(set) var selectedFile: RepoPath?
    /// Выделение, отличное от выбранного файла: группа, каталог или несколько строк.
    private var highlighted: Set<CommitFileRow.ID>?

    public init(mode: CommitFileListViewModeModel) {
        self.mode = mode
        mode.observeChanges(by: self) { [weak self] in self?.modeChanged() }
    }

    // MARK: - Файлы

    /// Файлы набора читаются. `resetSelection` — набор другой: выбор и свёрнутые каталоги сбрасываются.
    public func beginLoading(resetSelection: Bool) {
        if resetSelection {
            selectedFile = nil
            highlighted = nil
            collapsed = []
        }
        files = nil
        sections = []
        trees = []
    }

    public func setFiles(_ files: [CommitFile]) {
        replaceSections([CommitFileSection(files: files)])
    }

    /// Заменить файлы по группам. Свёрнутые строки сохраняются, выделение исчезнувших строк снимается.
    public func setSections(_ sections: [CommitFileSection]) {
        replaceSections(sections)
        let existing = Set(rows(collapsed: []).map(\.id))
        if let highlighted {
            let kept = highlighted.intersection(existing)
            self.highlighted = kept.isEmpty ? nil : kept
            if kept.isEmpty { selectedFile = nil }
        }
        if let selectedFile, !existing.contains(.file(selectedFile)) { self.selectedFile = nil }
    }

    private func replaceSections(_ sections: [CommitFileSection]) {
        files = sections.flatMap(\.files)
        self.sections = sections
        trees = sections.map { CommitFileTree.build($0.files) }
    }

    /// Файлы строк `rows` (группа и каталог — все их файлы) без повторов.
    public func files(in rows: Set<CommitFileRow.ID>) -> [RepoPath] {
        let containers = rows.filter { if case .file = $0 { false } else { true } }
        return sections.flatMap { section in
            section.files.map(\.path).filter { path in
                rows.contains(.file(path)) || containers.contains { Self.contains($0, path, in: section.group) }
            }
        }
    }

    /// Лежит ли файл `path` группы `group` внутри строки-контейнера `row`.
    private static func contains(_ row: CommitFileRow.ID, _ path: RepoPath, in group: ChangeGroup?) -> Bool {
        switch row {
        case .group(let own): own == group
        case .directory(let directory, let own): own == group && path.rawValue.hasPrefix(directory + "/")
        case .file: false
        }
    }

    // MARK: - Строки

    /// Строки списка файлов в текущем режиме, сверху вниз; пусто, пока файлы не прочитаны.
    public var rows: [CommitFileRow] { rows(collapsed: collapsed) }

    private func rows(collapsed: Set<CommitFileRow.ID>) -> [CommitFileRow] {
        zip(sections, trees).flatMap { section, tree -> [CommitFileRow] in
            let depth = section.group == nil ? 0 : 1
            let content: [CommitFileRow]
            switch mode.mode {
            case .list:
                content = section.files.map { CommitFileRow(kind: .file($0), depth: depth, group: section.group) }
            case .tree:
                content = CommitFileTree.rows(
                    tree, collapsed: Self.directories(in: collapsed, of: section.group), depth: depth,
                    group: section.group)
            }
            guard let group = section.group else { return content }
            let isExpanded = !collapsed.contains(.group(group))
            let header = CommitFileRow(
                kind: .group(group, fileCount: section.files.count, isExpanded: isExpanded), group: group)
            return isExpanded ? [header] + content : [header]
        }
    }

    private static func directories(in rows: Set<CommitFileRow.ID>, of group: ChangeGroup?) -> Set<String> {
        Set(rows.compactMap {
            if case .directory(let path, let own) = $0, own == group { path } else { nil }
        })
    }

    // MARK: - Выделение

    /// Отметить выбранный файл (список файлов, переход F7 / ⇧F7).
    public func selectFile(_ path: RepoPath?) {
        selectedFile = path
        highlighted = nil
    }

    /// Выделенные строки: группа, каталог или несколько строк, иначе выбранный файл.
    public var selectedRows: Set<CommitFileRow.ID> {
        highlighted ?? selectedFile.map { [.file($0)] } ?? []
    }

    /// Единственная выделенная строка; `nil` — выделения нет или строк несколько.
    public var selectedRow: CommitFileRow.ID? {
        selectedRows.count == 1 ? selectedRows.first : nil
    }

    /// Файлы выделенных строк (группа и каталог — все их файлы).
    public var selectedFiles: [RepoPath] { files(in: selectedRows) }

    /// Первый выделенный файл сверху; строки групп и каталогов не в счёте.
    public var firstSelectedFile: RepoPath? {
        let selected = selectedRows
        for row in rows {
            if case .file(let path) = row.id, selected.contains(row.id) { return path }
        }
        // Выбранный файл скрыт в свёрнутом каталоге.
        return files?.first { selected.contains(.file($0.path)) }?.path
    }

    /// Выбор строки списком. Возвращает файл, дифф которого нужно открыть; у группы и каталога — `nil`.
    @discardableResult
    public func selectRow(_ row: CommitFileRow.ID?) -> RepoPath? {
        switch row {
        case .group, .directory:
            highlighted = row.map { [$0] }
            return nil
        case .file(let path):
            selectFile(path)
            return path
        case nil:
            selectFile(nil)
            return nil
        }
    }

    /// То же для списка с множественным выделением; у нескольких строк дифф не открывается.
    @discardableResult
    public func selectRows(_ rows: Set<CommitFileRow.ID>) -> RepoPath? {
        guard rows.count > 1 else { return selectRow(rows.first) }
        highlighted = rows
        return nil
    }

    // MARK: - Сворачивание

    /// Свёрнутые каталоги (пути).
    public var collapsedDirectories: Set<String> {
        Set(collapsed.compactMap { if case .directory(let path, _) = $0 { path } else { nil } })
    }

    /// Свернуть или раскрыть группу либо каталог. Свёрнутая строка, внутри которой было выделение,
    /// выделяется сама: выделение не остаётся на скрытой строке.
    public func setExpanded(_ row: CommitFileRow.ID, _ expanded: Bool) {
        if expanded {
            collapsed.remove(row)
            return
        }
        collapsed.insert(row)
        let hidden = selectedRows.filter { isInside($0, of: row) }
        guard !hidden.isEmpty else { return }
        highlighted = selectedRows.subtracting(hidden).union([row])
    }

    private func isInside(_ row: CommitFileRow.ID, of container: CommitFileRow.ID) -> Bool {
        switch row {
        case .group: false
        case .directory(let path, let group):
            row != container && Self.contains(container, RepoPath(path), in: group)
        case .file(let path):
            files(in: [container]).contains(path)
        }
    }

    public func setDirectory(_ path: String, expanded: Bool) {
        setExpanded(.directory(path), expanded)
    }

    public func toggle(_ row: CommitFileRow.ID) {
        setExpanded(row, collapsed.contains(row))
    }

    public func toggleDirectory(_ path: String) { toggle(.directory(path)) }

    public func expandAll() { collapsed = [] }

    /// Свернуть строки верхнего уровня.
    public func collapseAll() {
        for row in rows where row.depth == 0 {
            if case .file = row.id { continue }
            setExpanded(row.id, false)
        }
    }

    /// ← / → в списке (`TreeArrowNavigation`); `nil` — сворачивать нечего (плоский список без групп)
    /// или выделена не одна строка, клавиша не обработана. Свернуть и раскрыть модель делает сама,
    /// переход выделения выполняет список — как выбор строки.
    public func handleTreeArrow(_ direction: TreeArrowDirection) -> FileTreeArrowOutcome? {
        guard mode.mode == .tree || sections.contains(where: { $0.group != nil }) else { return nil }
        let rows = rows
        guard let selectedRow, let index = rows.firstIndex(where: { $0.id == selectedRow }) else { return nil }
        let row = rows[index]
        let isExpanded: Bool? = switch row.kind {
        case .group(_, _, let isExpanded), .directory(_, _, let isExpanded): isExpanded
        case .file: nil
        }
        let child = index + 1 < rows.count && rows[index + 1].depth > row.depth ? rows[index + 1].id : nil
        let parent = rows[..<index].last { $0.depth < row.depth }?.id
        let action = TreeArrowNavigation.action(
            for: direction, isDirectory: isExpanded != nil, isExpanded: isExpanded ?? false,
            hasChildren: child != nil, hasParent: parent != nil)
        switch action {
        case .expand, .collapse:
            setExpanded(row.id, action == .expand)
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

    // MARK: - Соседи

    /// Сосед файла `path` в порядке показа; `nil` — край списка или файлы не прочитаны.
    public func neighbor(of path: RepoPath, direction: DiffStepDirection) -> RepoPath? {
        CommitFileTree.neighbor(of: path, all: rows(collapsed: []), visible: rows, direction: direction)
    }

    /// Режим сменился — в этом окне или в другом: выбранный файл сохраняется и в дереве виден.
    private func modeChanged() {
        highlighted = nil
        guard mode.mode == .tree, let selectedFile else { return }
        collapsed = collapsed.filter { row in
            if case .directory(let path, _) = row { !selectedFile.rawValue.hasPrefix(path + "/") } else { true }
        }
    }
}
