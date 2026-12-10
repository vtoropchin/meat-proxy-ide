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
        case .changes: "Changes"
        case .unversioned: "Unversioned Files"
        case .conflicts: "Merge Conflicts"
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
            let folder = Folder()
            for (entry, fileStatus) in entries {
                folder.insert(entry, fileStatus, components: entry.path.rawValue.split(separator: "/").map(String.init))
            }
            let children = folder.nodes(group: group, parentPath: "")
            return ChangeTreeNode(
                id: "g:\(group.rawValue)", kind: .group(group), group: group, title: group.title, children: children,
                files: children.flatMap(\.files))
        }
    }

    /// Каталог при построении (ссылочный тип: проще вставлять по пути).
    private final class Folder {
        var folders: [String: Folder] = [:]
        var files: [(name: String, entry: StatusEntry, status: CommitFileStatus)] = []

        func insert(_ entry: StatusEntry, _ status: CommitFileStatus, components: [String]) {
            guard components.count > 1 else {
                files.append((components.first ?? entry.path.rawValue, entry, status))
                return
            }
            let child = folders[components[0]] ?? Folder()
            folders[components[0]] = child
            child.insert(entry, status, components: Array(components.dropFirst()))
        }

        func nodes(group: ChangeGroup, parentPath: String) -> [ChangeTreeNode] {
            let directories = folders.keys.sorted(by: ChangeTree.precedes).map { name -> ChangeTreeNode in
                // Сжатие: каталог без файлов с единственным подкаталогом сливается с ним.
                var title = name
                var folder = folders[name]!
                while folder.files.isEmpty, folder.folders.count == 1, let (next, inner) = folder.folders.first {
                    title += "/" + next
                    folder = inner
                }
                let path = parentPath.isEmpty ? title : parentPath + "/" + title
                let children = folder.nodes(group: group, parentPath: path)
                return ChangeTreeNode(
                    id: "d:\(group.rawValue):\(path)", kind: .directory(path: path), group: group, title: title,
                    children: children, files: children.flatMap(\.files))
            }
            let fileNodes = files.sorted { ChangeTree.precedes($0.name, $1.name) }.map { file in
                ChangeTreeNode(
                    id: "f:\(group.rawValue):\(file.entry.path.rawValue)", kind: .file(file.entry, file.status),
                    group: group, title: file.name, children: [], files: [file.entry.path])
            }
            return directories + fileNodes
        }
    }

    static func precedes(_ lhs: String, _ rhs: String) -> Bool {
        let (left, right) = (lhs.lowercased(), rhs.lowercased())
        return left == right ? lhs < rhs : left < right
    }
}
