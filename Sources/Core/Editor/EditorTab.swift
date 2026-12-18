/// Вкладка центральной области окна: файл редактора или preview-вкладка диффа файла коммита.
public enum EditorTab: Hashable, Sendable {
    case file(RepoPath)
    /// Единственная на окно вкладка диффа файла коммита (`EditorSession.commitDiff`).
    case commitDiff
}

/// Preview-вкладка диффа файла коммита (только просмотр): одна на окно, следующий выбор
/// файла в логе заменяет её содержимое.
public struct CommitDiffTab: Hashable, Sendable {
    /// Коммит диффа; при мультивыборе — самый новый из выбранных, менявших файл.
    public var commit: ObjectID
    public var path: RepoPath
    /// Самый старый выбранный коммит, менявший файл; `nil` — дифф одного коммита.
    public var oldest: ObjectID?
    /// Прежний путь файла (мультивыбор).
    public var oldPath: RepoPath?
    /// Сколько коммитов выбрано в логе (1 — дифф одного коммита).
    public var count: Int

    public init(commit: ObjectID, path: RepoPath, oldest: ObjectID? = nil, oldPath: RepoPath? = nil, count: Int = 1) {
        self.commit = commit
        self.path = path
        self.oldest = oldest
        self.oldPath = oldPath
        self.count = count
    }

    /// Что показывает вьюер.
    public var source: DiffSource {
        if let oldest { .commitSpan(oldest: oldest, newest: commit, path, oldPath: oldPath) } else { .commit(commit, path) }
    }

    /// Заголовок вкладки: «<имя файла> @ <короткий sha>» или «<имя файла> @ <N> commits».
    public var title: String {
        oldest == nil
            ? "\(path.fileName) @ \(commit.short())"
            : String(localized: "\(path.fileName) @ \(count) commits", table: "Core", comment: "Diff tab title: file name, number of selected commits")
    }

    /// Подсказка вкладки: полный путь и коммит.
    public var toolTip: String {
        guard let oldest else { return "\(path.rawValue)\n\(commit.hex)" }
        return "\(path.rawValue)\n\(oldest.short())…\(commit.short())"
    }
}
