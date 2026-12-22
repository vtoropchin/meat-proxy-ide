/// Вкладка центральной области окна: файл редактора или preview-вкладка диффа.
public enum EditorTab: Hashable, Sendable {
    case file(RepoPath)
    /// Единственная на окно вкладка диффа (`EditorSession.diff`).
    case diff
}

/// Preview-вкладка диффа файла: одна на окно, следующий выбор файла в любом списке (панель коммита,
/// Git log, PR/MR, окно Push) заменяет её содержимое.
public struct DiffTab: Hashable, Sendable {
    public enum Content: Hashable, Sendable {
        /// Незакоммиченные изменения файла: HEAD ↔ рабочее дерево, с выбором строк для коммита.
        case localChanges
        /// Коммит ↔ первый родитель.
        case commit(ObjectID)
        /// Несколько выбранных коммитов лога: `count` — сколько выбрано, `oldest` и `newest` —
        /// самый старый и самый новый из них, менявшие файл.
        case commits(oldest: ObjectID, newest: ObjectID, count: Int)
        /// PR/MR: `head` ↔ общая база с `base`.
        case pullRequest(number: Int, kind: HostingKind, base: ObjectID, head: ObjectID)
        /// Все исходящие коммиты ветки (окно Push).
        case outgoing(base: ObjectID, head: ObjectID, count: Int)
    }

    /// Список файлов, из которого открыта вкладка: он даёт соседей F7 / ⇧F7.
    public enum List: Hashable, Sendable {
        case localChanges, log, pullRequests, push
    }

    public var content: Content
    public var path: RepoPath
    /// Прежний путь переименованного файла (кроме диффа одного коммита и локальных изменений).
    public var oldPath: RepoPath?
    public var list: List

    public init(_ content: Content, path: RepoPath, oldPath: RepoPath? = nil, list: List) {
        self.content = content
        self.path = path
        self.oldPath = oldPath
        self.list = list
    }

    /// Незакоммиченные изменения файла.
    public static func localChanges(_ path: RepoPath) -> DiffTab {
        DiffTab(.localChanges, path: path, list: .localChanges)
    }

    /// Файл коммита из Git log.
    public static func commit(_ commit: ObjectID, _ path: RepoPath) -> DiffTab {
        DiffTab(.commit(commit), path: path, list: .log)
    }

    /// Что показывает вьюер. `status` нужен локальным изменениям: неотслеживаемый файл читается иначе.
    public func source(in status: WorkingTreeStatus?) -> DiffSource {
        switch content {
        case .localChanges:
            // Две записи пути — `git rm --cached`: это изменение отслеживаемого файла (`ChangeSections`).
            status?.entries.filter { $0.path == path }.map(\.kind) == [.untracked]
                ? .untracked(path) : .workingTree(path)
        case .commit(let id): .commit(id, path)
        case .commits(let oldest, let newest, _): .commitSpan(oldest: oldest, newest: newest, path, oldPath: oldPath)
        case .pullRequest(_, _, let base, let head), .outgoing(let base, let head, _):
            .range(base: base, head: head, path, oldPath: oldPath)
        }
    }

    /// Заголовок вкладки: имя файла и откуда дифф — коммит, число коммитов, PR/MR или локальные изменения.
    public var title: String {
        switch content {
        case .localChanges:
            String(localized: "\(path.fileName) (local changes)", table: "Core", comment: "Diff tab title: file name, uncommitted changes")
        case .commit(let id), .outgoing(_, let id, 1): "\(path.fileName) @ \(id.short())"
        case .commits(_, _, let count), .outgoing(_, _, let count):
            String(localized: "\(path.fileName) @ \(count) commits", table: "Core", comment: "Diff tab title: file name, number of selected commits")
        case .pullRequest(let number, _, _, _): "\(path.fileName) @ #\(number)"
        }
    }

    /// Подсказка вкладки: полный путь и коммиты или PR/MR.
    public var toolTip: String {
        switch content {
        case .localChanges: path.rawValue
        case .commit(let id): "\(path.rawValue)\n\(id.hex)"
        case .commits(let first, let last, _), .outgoing(let first, let last, _):
            "\(path.rawValue)\n\(first.short())…\(last.short())"
        case .pullRequest(let number, let kind, _, _):
            "\(path.rawValue)\n\(kind.pullRequestAbbreviation) #\(number)"
        }
    }
}
