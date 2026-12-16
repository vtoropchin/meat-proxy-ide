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

    /// `store == nil` — выбор живёт только в памяти.
    public init(store: (any CommitFileListViewModeStore)? = nil) {
        self.store = store
        mode = store?.loadMode() ?? .tree
    }

    public func toggle() {
        mode = mode == .tree ? .list : .tree
        store?.saveMode(mode)
    }
}

/// Строка списка файлов коммита: каталог дерева или файл.
public struct CommitFileRow: Identifiable, Equatable, Sendable {
    public enum ID: Hashable, Sendable {
        /// Полный путь каталога.
        case directory(String)
        case file(RepoPath)
    }

    public enum Kind: Equatable, Sendable {
        /// `title` — имя каталога или сжатая цепочка `a/b/c`.
        case directory(path: String, title: String, isExpanded: Bool)
        case file(CommitFile)
    }

    public var kind: Kind
    /// Вложенность в дереве; в плоском списке 0.
    public var depth: Int

    public init(kind: Kind, depth: Int = 0) {
        self.kind = kind
        self.depth = depth
    }

    public var id: ID {
        switch kind {
        case .directory(let path, _, _): .directory(path)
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
    public static func rows(_ nodes: [Node], collapsed: Set<String>, depth: Int = 0) -> [CommitFileRow] {
        nodes.flatMap { node -> [CommitFileRow] in
            switch node {
            case .file(_, let file):
                return [CommitFileRow(kind: .file(file), depth: depth)]
            case .directory(let directory):
                let isExpanded = !collapsed.contains(directory.path)
                let row = CommitFileRow(
                    kind: .directory(path: directory.path, title: directory.title, isExpanded: isExpanded), depth: depth)
                return isExpanded ? [row] + rows(directory.children, collapsed: collapsed, depth: depth + 1) : [row]
            }
        }
    }

    /// Сосед файла среди видимых файлов дерева. Сам файл может быть скрыт свёрнутым каталогом —
    /// позиция берётся по полному дереву.
    public static func neighbor(
        of path: RepoPath, in nodes: [Node], collapsed: Set<String>, direction: DiffStepDirection
    ) -> RepoPath? {
        let all = filePaths(rows(nodes, collapsed: []))
        let visible = Set(filePaths(rows(nodes, collapsed: collapsed)))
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
