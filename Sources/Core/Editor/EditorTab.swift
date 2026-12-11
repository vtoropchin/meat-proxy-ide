/// Вкладка центральной области окна: файл редактора или preview-вкладка диффа файла коммита.
public enum EditorTab: Hashable, Sendable {
    case file(RepoPath)
    /// Единственная на окно вкладка диффа файла коммита (`EditorSession.commitDiff`).
    case commitDiff
}

/// Preview-вкладка диффа файла коммита (только просмотр): одна на окно, следующий выбор
/// файла в логе заменяет её содержимое.
public struct CommitDiffTab: Hashable, Sendable {
    public var commit: ObjectID
    public var path: RepoPath

    public init(commit: ObjectID, path: RepoPath) {
        self.commit = commit
        self.path = path
    }

    /// Заголовок вкладки: «<имя файла> @ <короткий sha>».
    public var title: String { "\(path.fileName) @ \(commit.short())" }

    /// Подсказка вкладки: полный путь и коммит.
    public var toolTip: String { "\(path.rawValue)\n\(commit.hex)" }
}
