/// Что показывает diff-вьюер: файл рабочего дерева против HEAD или файл коммита против
/// первого родителя.
public enum DiffSource: Equatable, Sendable {
    /// HEAD ↔ рабочее дерево (все незакоммиченные изменения файла).
    case workingTree(RepoPath)
    /// Неотслеживаемый файл: пусто ↔ рабочее дерево.
    case untracked(RepoPath)
    /// Коммит ↔ первый родитель.
    case commit(ObjectID, RepoPath)
    /// Файл PR/MR: `head` ↔ общая база с `base` (только просмотр). `oldPath` — прежний путь
    /// переименованного файла: без него git не увидит переименование.
    case range(base: ObjectID, head: ObjectID, RepoPath, oldPath: RepoPath? = nil)
    /// Файл нескольких коммитов лога: от первого родителя `oldest` до `newest` (только просмотр).
    case commitSpan(oldest: ObjectID, newest: ObjectID, RepoPath, oldPath: RepoPath? = nil)

    public var path: RepoPath {
        switch self {
        case .workingTree(let path), .untracked(let path), .commit(_, let path), .range(_, _, let path, _), .commitSpan(_, _, let path, _): path
        }
    }

    /// Можно ли выбирать изменения для коммита: только незакоммиченные изменения.
    public var allowsSelection: Bool {
        switch self {
        case .workingTree, .untracked: true
        case .commit, .range, .commitSpan: false
        }
    }

    var target: DiffTarget {
        switch self {
        case .workingTree: .workingTreeAgainstHead
        case .untracked(let path): .untracked(path)
        case .commit(let id, _): .commit(id)
        case .range(let base, let head, _, _): .range(base: base, head: head)
        case .commitSpan(let oldest, let newest, _, _): .commitSpan(oldest: oldest, newest: newest)
        }
    }

    var pathspec: [RepoPath] {
        switch self {
        case .workingTree(let path), .commit(_, let path): [path]
        case .range(_, _, let path, let oldPath), .commitSpan(_, _, let path, let oldPath):
            [oldPath, path].compactMap { $0 }
        // Для --no-index путь передаёт сама цель.
        case .untracked: []
        }
    }
}

/// Результат загрузки: документ или «изменений нет».
public enum DiffLoadResult: Equatable, Sendable {
    case document(DiffDocument)
    case identical
}

/// Сценарий загрузки диффа для вьюера: читает дифф файла с полным контекстом через порт
/// и готовит документ. Выполняется вне главного потока.
public enum DiffLoader {
    @concurrent
    public static func load(_ source: DiffSource, using reader: any DiffReading) async throws -> DiffLoadResult {
        let diffs = try await reader.diff(
            source.target, paths: source.pathspec, contextLines: DiffDocument.fullFileContext)
        try Task.checkCancellation()
        guard let diff = diffs.first(where: { $0.newPath == source.path || $0.oldPath == source.path })
            ?? diffs.first
        else { return .identical }
        return .document(DiffDocument(diff: diff))
    }
}
