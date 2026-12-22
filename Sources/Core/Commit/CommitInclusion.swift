/// Выбор строк файла, сделанный во diff-вьюере, вместе с документом, по которому он сделан.
public struct PartialChange: Equatable, Sendable {
    public var document: DiffDocument
    public var selection: DiffSelection

    public init(document: DiffDocument, selection: DiffSelection) {
        self.document = document
        self.selection = selection
    }
}

/// Что из изменений рабочего дерева войдёт в коммит: флажки файлов и выбранные строки.
///
/// Правила:
/// - новый изменённый отслеживаемый файл включается по умолчанию, неотслеживаемый — нет;
///   выбор пользователя для уже известных файлов переживает обновление status;
/// - файлы конфликтов не включаются никогда;
/// - частичный выбор (часть строк) хранится вместе с документом диффа; снятые все строки
///   выключают файл, выбранные все — делают его целым;
/// - смена HEAD (коммит, checkout) сбрасывает частичные выборы: дифф строился от прежнего HEAD.
public struct CommitInclusion: Equatable, Sendable {
    public private(set) var included: Set<RepoPath> = []
    public private(set) var partial: [RepoPath: PartialChange] = [:]
    /// Файлы, которые можно включать (изменения без конфликтов).
    public private(set) var selectable: Set<RepoPath> = []
    private var known: Set<RepoPath> = []
    private var head: ObjectID?
    private var hasStatus = false

    public init() {}

    /// Привести выбор к новому status.
    public mutating func update(with status: WorkingTreeStatus) {
        if hasStatus, head != status.branch.head {
            partial = [:]
        }
        head = status.branch.head
        hasStatus = true

        var present = Set<RepoPath>()
        var nextSelectable = Set<RepoPath>()
        for entry in status.entries {
            guard let fileStatus = CommitFileStatus(entry) else { continue }
            present.insert(entry.path)
            if fileStatus == .conflicted { continue }
            nextSelectable.insert(entry.path)
            if !known.contains(entry.path), fileStatus != .untracked {
                included.insert(entry.path)
            }
        }
        // Файл перестал быть изменённым или стал конфликтным — выбор забывается.
        included.formIntersection(nextSelectable)
        partial = partial.filter { nextSelectable.contains($0.key) }
        known = present
        selectable = nextSelectable
    }

    /// Флажок файла: частично — выбрана часть строк.
    public func state(of path: RepoPath) -> SelectionState {
        guard included.contains(path) else { return .off }
        return partial[path] == nil ? .on : .mixed
    }

    /// Флажок группы файлов (каталог, группа): выбираемые файлы, без конфликтов.
    public func state(of paths: [RepoPath]) -> SelectionState {
        let candidates = paths.filter(selectable.contains)
        guard !candidates.isEmpty else { return .off }
        var states = Set<SelectionState>()
        for path in candidates {
            states.insert(state(of: path))
            if states.count > 1 { return .mixed }
        }
        return states.first ?? .off
    }

    /// Включить или выключить файлы целиком (частичный выбор сбрасывается).
    public mutating func set(_ paths: [RepoPath], included isIncluded: Bool) {
        for path in paths where selectable.contains(path) {
            partial[path] = nil
            if isIncluded { included.insert(path) } else { included.remove(path) }
        }
    }

    /// Щелчок по флажку: всё включённое выключается, иначе включается целиком.
    public mutating func toggle(_ paths: [RepoPath]) {
        set(paths, included: state(of: paths) != .on)
    }

    /// Выбор из diff-вьюера.
    public mutating func apply(_ scope: DiffCommitScope, document: DiffDocument?, for path: RepoPath) {
        guard selectable.contains(path), case .lines(let selection) = scope, let document,
            document.supportsPartialSelection
        else { return }
        if selection.isEmpty {
            set([path], included: false)
        } else if selection == DiffSelection.all(in: document) {
            set([path], included: true)
        } else {
            included.insert(path)
            partial[path] = PartialChange(document: document, selection: selection)
        }
    }

    /// Выбор файла в строках документа `document`. Частичный выбор мог быть сделан по другой версии
    /// файла: номера строк переносятся по содержимому блоков, а не берутся как есть.
    public func selection(for path: RepoPath, in document: DiffDocument) -> DiffSelection {
        guard included.contains(path) else { return DiffSelection() }
        guard let change = partial[path] else { return .all(in: document) }
        return change.document == document
            ? change.selection : change.selection.carried(from: change.document, to: document)
    }

    /// Заменить документ частичного выбора перечитанным (выбор переносится по содержимому
    /// блоков); файл без изменений выключается.
    public mutating func refreshPartial(_ path: RepoPath, with document: DiffDocument?) {
        guard let change = partial[path] else { return }
        guard let document else {
            set([path], included: false)
            return
        }
        apply(.lines(change.selection.carried(from: change.document, to: document)), document: document, for: path)
    }

    public var isEmpty: Bool { included.isEmpty }

    /// Набор изменений для коммита по текущему status.
    public func changeSet(for status: WorkingTreeStatus) throws -> CommitChangeSet {
        var files: [CommitChangeSet.File] = []
        for entry in status.entries.sorted(by: { $0.path < $1.path }) where included.contains(entry.path) {
            if let change = partial[entry.path] {
                guard let patch = try change.selection.indexPatch(for: change.document) else { continue }
                files.append(CommitChangeSet.File(path: entry.path, content: .patch(patch)))
            } else {
                files.append(CommitChangeSet.File(path: entry.path, originalPath: entry.originalPath))
            }
        }
        return CommitChangeSet(files: files)
    }
}
