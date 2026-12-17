import Foundation

/// Группа дерева изменений панели коммита.
public enum ChangeGroup: String, CaseIterable, Sendable {
    /// Изменения отслеживаемых файлов относительно HEAD.
    case changes
    /// Неотслеживаемые файлы (unversioned).
    case unversioned
    /// Неразрешённые конфликты слияния: в коммит из панели не входят.
    case conflicts

    public var title: String {
        switch self {
        case .changes: String(localized: "Changes", table: "Core", comment: "Commit panel group of tracked changes")
        case .unversioned: String(localized: "Unversioned Files", table: "Core", comment: "Commit panel group of untracked files")
        case .conflicts: String(localized: "Merge Conflicts", table: "Core", comment: "Commit panel group of conflicted files")
        }
    }

    /// Можно ли включать файлы группы в коммит.
    public var isSelectable: Bool { self != .conflicts }
}

/// Изменение файла относительно HEAD — то, что показывает панель (staging скрыт).
public enum CommitFileStatus: Equatable, Sendable {
    case modified
    case added
    case deleted
    case renamed
    case untracked
    case conflicted

    /// Сводит две стороны `git status` (HEAD → индекс → рабочее дерево) к изменению
    /// HEAD → рабочее дерево. `nil` — относительно HEAD изменений нет (добавлен в индекс
    /// и удалён с диска) или файл игнорируется.
    public init?(_ entry: StatusEntry) {
        switch entry.kind {
        case .ignored: return nil
        case .untracked: self = .untracked
        case .conflicted: self = .conflicted
        case .tracked:
            switch (entry.index, entry.workTree) {
            case (nil, nil): return nil
            case (.added?, .deleted?): return nil
            case (.added?, _), (.copied?, _): self = .added
            case (_, .deleted?), (.deleted?, _): self = .deleted
            case (.renamed?, _): self = .renamed
            default: self = .modified
            }
        }
    }
}

/// Узел дерева изменений: группа, каталог или файл.
public struct ChangeTreeNode: Identifiable, Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case group(ChangeGroup)
        /// Каталог; `path` — полный путь от корня репозитория.
        case directory(path: String)
        case file(StatusEntry, CommitFileStatus)
    }

    /// Устойчивый ключ (раскрытие и выделение переживают обновление дерева).
    public var id: String
    public var kind: Kind
    /// Группа, в которой стоит узел.
    public var group: ChangeGroup
    /// Подпись: имя группы, путь каталога (цепочка вложенных каталогов сжата: `Sources/Core`)
    /// или имя файла.
    public var title: String
    public var children: [ChangeTreeNode]
    /// Все файлы узла и его потомков — для флажка и счётчика.
    public var files: [RepoPath]

    public var entry: StatusEntry? {
        if case .file(let entry, _) = kind { return entry }
        return nil
    }
}

/// Дерево изменений для панели коммита: группы → каталоги → файлы.
public enum ChangeTree {
    /// Узлы верхнего уровня — непустые группы в порядке `ChangeGroup.allCases`.
    /// Внутри: сначала каталоги, затем файлы, по имени без учёта регистра.
    public static func build(from status: WorkingTreeStatus) -> [ChangeTreeNode] {
        var byGroup: [ChangeGroup: [(StatusEntry, CommitFileStatus)]] = [:]
        for entry in status.entries {
            guard let fileStatus = CommitFileStatus(entry) else { continue }
            let group: ChangeGroup = switch fileStatus {
            case .untracked: .unversioned
            case .conflicted: .conflicts
            default: .changes
            }
            byGroup[group, default: []].append((entry, fileStatus))
        }
        return ChangeGroup.allCases.compactMap { group -> ChangeTreeNode? in
            guard let entries = byGroup[group], !entries.isEmpty else { return nil }
            let tree = PathTree.build(entries.map { FileLeaf(entry: $0.0, status: $0.1) }) { $0.entry.path }
            let children = tree.map { node(from: $0, group: group) }
            return ChangeTreeNode(
                id: "g:\(group.rawValue)", kind: .group(group), group: group, title: group.title, children: children,
                files: children.flatMap(\.files))
        }
    }

    private struct FileLeaf: Sendable {
        var entry: StatusEntry
        var status: CommitFileStatus
    }

    private static func node(from node: PathTree.Node<FileLeaf>, group: ChangeGroup) -> ChangeTreeNode {
        switch node {
        case .directory(let directory):
            let children = directory.children.map { self.node(from: $0, group: group) }
            return ChangeTreeNode(
                id: "d:\(group.rawValue):\(directory.path)", kind: .directory(path: directory.path), group: group,
                title: directory.title, children: children, files: children.flatMap(\.files))
        case .file(let name, let leaf):
            return ChangeTreeNode(
                id: "f:\(group.rawValue):\(leaf.entry.path.rawValue)", kind: .file(leaf.entry, leaf.status),
                group: group, title: name, children: [], files: [leaf.entry.path])
        }
    }
}
