import Observation

/// Как показаны файлы коммита в Git log.
public enum CommitFileListViewMode: String, CaseIterable, Sendable {
    /// Дерево каталогов.
    case tree
    /// Плоский список в порядке git.
    case list
}

/// Хранилище выбранного режима (реализация — Main).
@MainActor
public protocol CommitFileListViewModeStore {
    func loadMode() -> CommitFileListViewMode?
    func saveMode(_ mode: CommitFileListViewMode)
}

/// Режим один на всё приложение: переключение применяется ко всем окнам и переживает перезапуск.
@MainActor
@Observable
public final class CommitFileListViewModeModel {
    public private(set) var mode: CommitFileListViewMode
    @ObservationIgnored private let store: (any CommitFileListViewModeStore)?
    @ObservationIgnored private var observers: [Observer] = []

    private struct Observer {
        weak var owner: AnyObject?
        let action: @MainActor () -> Void
    }

    /// `store == nil` — выбор живёт только в памяти.
    public init(store: (any CommitFileListViewModeStore)? = nil) {
        self.store = store
        mode = store?.loadMode() ?? .tree
    }

    public func toggle() {
        mode = mode == .tree ? .list : .tree
        store?.saveMode(mode)
        observers.removeAll { $0.owner == nil }
        for observer in observers { observer.action() }
    }

    /// Вызывать `action` сразу после каждой смены режима, откуда бы она ни пришла, пока жив
    /// `owner` (модель окна: режим общий, а раскрытые каталоги у каждого окна свои).
    func observeChanges(by owner: AnyObject, _ action: @escaping @MainActor () -> Void) {
        observers.removeAll { $0.owner == nil }
        observers.append(Observer(owner: owner, action: action))
    }
}

/// Файлы одной группы списка; `group == nil` — список без групп (коммит, PR/MR, Push).
public struct CommitFileSection: Equatable, Sendable {
    public var group: ChangeGroup?
    public var files: [CommitFile]

    public init(group: ChangeGroup? = nil, files: [CommitFile]) {
        self.group = group
        self.files = files
    }
}

/// Строка списка файлов: группа изменений, каталог дерева или файл.
public struct CommitFileRow: Identifiable, Equatable, Sendable {
    public enum ID: Hashable, Sendable {
        case group(ChangeGroup)
        /// Полный путь каталога; один каталог бывает в нескольких группах.
        case directory(String, group: ChangeGroup? = nil)
        case file(RepoPath)
    }

    public enum Kind: Equatable, Sendable {
        case group(ChangeGroup, fileCount: Int, isExpanded: Bool)
        /// `title` — имя каталога или сжатая цепочка `a/b/c`.
        case directory(path: String, title: String, isExpanded: Bool)
        case file(CommitFile)
    }

    public var kind: Kind
    /// Вложенность: в плоском списке без групп 0.
    public var depth: Int
    /// Группа, в которой стоит строка; `nil` — список без групп.
    public var group: ChangeGroup?

    public init(kind: Kind, depth: Int = 0, group: ChangeGroup? = nil) {
        self.kind = kind
        self.depth = depth
        self.group = group
    }

    public var id: ID {
        switch kind {
        case .group(let group, _, _): .group(group)
        case .directory(let path, _, _): .directory(path, group: group)
        case .file(let file): .file(file.path)
        }
    }
}

/// Порядок показа файлов коммита: чистые функции над деревом путей.
public enum CommitFileTree {
    public typealias Node = PathTree.Node<CommitFile>

    public static func build(_ files: [CommitFile]) -> [Node] {
        PathTree.build(files) { $0.path }
    }

    /// Видимые строки дерева сверху вниз; содержимое свёрнутых каталогов пропущено.
    public static func rows(
        _ nodes: [Node], collapsed: Set<String>, depth: Int = 0, group: ChangeGroup? = nil
    ) -> [CommitFileRow] {
        nodes.flatMap { node -> [CommitFileRow] in
            switch node {
            case .file(_, let file):
                return [CommitFileRow(kind: .file(file), depth: depth, group: group)]
            case .directory(let directory):
                let isExpanded = !collapsed.contains(directory.path)
                let row = CommitFileRow(
                    kind: .directory(path: directory.path, title: directory.title, isExpanded: isExpanded), depth: depth,
                    group: group)
                return isExpanded
                    ? [row] + rows(directory.children, collapsed: collapsed, depth: depth + 1, group: group) : [row]
            }
        }
    }

    /// Сосед файла среди видимых файлов; `all` — все строки, `visible` — без содержимого свёрнутых.
    /// Сам файл может быть скрыт свёрнутым каталогом — позиция берётся по полному списку.
    public static func neighbor(
        of path: RepoPath, all: [CommitFileRow], visible: [CommitFileRow], direction: DiffStepDirection
    ) -> RepoPath? {
        let all = filePaths(all)
        let visible = Set(filePaths(visible))
        guard let index = all.firstIndex(of: path) else { return nil }
        let rest = direction == .forward ? Array(all[(index + 1)...]) : all[..<index].reversed()
        return rest.first(where: visible.contains)
    }

    private static func filePaths(_ rows: [CommitFileRow]) -> [RepoPath] {
        rows.compactMap {
            if case .file(let file) = $0.kind { file.path } else { nil }
        }
    }
}
