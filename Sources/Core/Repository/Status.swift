/// Состояние рабочего дерева: ветка и изменённые файлы (`git status`).
public struct WorkingTreeStatus: Equatable, Sendable {
    public var branch: BranchStatus
    public var entries: [StatusEntry]

    public init(branch: BranchStatus, entries: [StatusEntry]) {
        self.branch = branch
        self.entries = entries
    }

    /// Файлы с изменениями в индексе (то, что попадёт в коммит).
    public var staged: [StatusEntry] { entries.filter { $0.index != nil && !$0.isConflicted } }
    /// Файлы с изменениями рабочего дерева относительно индекса (включая неотслеживаемые).
    public var unstaged: [StatusEntry] {
        entries.filter { ($0.workTree != nil || $0.kind == .untracked) && !$0.isConflicted }
    }
    public var conflicted: [StatusEntry] { entries.filter(\.isConflicted) }
    public var hasChanges: Bool { entries.contains { $0.kind != .ignored } }
}

/// Текущая ветка и её отношение к upstream.
public struct BranchStatus: Equatable, Sendable {
    /// Коммит HEAD; `nil` в репозитории без коммитов.
    public var head: ObjectID?
    /// Короткое имя ветки; `nil` при detached HEAD.
    public var name: String?
    /// Upstream в форме `origin/main`.
    public var upstream: String?
    /// Коммитов впереди и позади upstream; `nil`, если upstream не задан или пропал.
    public var ahead: Int?
    public var behind: Int?

    public init(
        head: ObjectID? = nil, name: String? = nil, upstream: String? = nil,
        ahead: Int? = nil, behind: Int? = nil
    ) {
        self.head = head
        self.name = name
        self.upstream = upstream
        self.ahead = ahead
        self.behind = behind
    }

    public var isDetached: Bool { name == nil }
}

/// Вид изменения файла с одной стороны (индекс или рабочее дерево).
public enum FileChange: Equatable, Sendable {
    case modified
    case typeChanged
    case added
    case deleted
    case renamed
    case copied
}

/// Одна строка `git status`: файл и его изменения в индексе и рабочем дереве.
public struct StatusEntry: Equatable, Sendable, Identifiable {
    public enum Kind: Equatable, Sendable {
        case tracked
        case untracked
        case ignored
        case conflicted(ConflictKind)
    }

    public var path: RepoPath
    /// Исходный путь при переименовании/копировании.
    public var originalPath: RepoPath?
    public var kind: Kind
    /// Изменение HEAD → индекс; `nil`, если в индексе изменений нет.
    public var index: FileChange?
    /// Изменение индекс → рабочее дерево; `nil`, если изменений нет.
    public var workTree: FileChange?
    /// Файл — подмодуль.
    public var isSubmodule: Bool

    public init(
        path: RepoPath, originalPath: RepoPath? = nil, kind: Kind = .tracked,
        index: FileChange? = nil, workTree: FileChange? = nil, isSubmodule: Bool = false
    ) {
        self.path = path
        self.originalPath = originalPath
        self.kind = kind
        self.index = index
        self.workTree = workTree
        self.isSubmodule = isSubmodule
    }

    public var id: RepoPath { path }

    public var isConflicted: Bool {
        if case .conflicted = kind { return true }
        return false
    }
}

/// Тип конфликта слияния по двум буквам `git status` (`DD`, `AU`, `UD`, `UA`, `DU`, `AA`, `UU`).
public enum ConflictKind: Equatable, Sendable {
    case bothDeleted
    case addedByUs
    case deletedByThem
    case addedByThem
    case deletedByUs
    case bothAdded
    case bothModified
}

/// Незавершённая многошаговая операция в репозитории.
public enum InProgressOperation: Equatable, Sendable {
    case none
    case merge
    case rebase
    case cherryPick
    case revert
}
