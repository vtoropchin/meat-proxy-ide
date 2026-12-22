/// Вкладка центральной области окна: файл редактора или preview-вкладка диффа файла коммита.
public enum EditorTab: Hashable, Sendable {
    case file(RepoPath)
    /// Единственная на окно вкладка диффа файла коммита (`EditorSession.commitDiff`).
    case commitDiff
}

/// PR/MR, дифф файла которого показывает вкладка: диапазон `base...commit` вкладки.
public struct PullRequestDiffOrigin: Hashable, Sendable {
    public var number: Int
    public var kind: HostingKind
    public var base: ObjectID

    public init(number: Int, kind: HostingKind, base: ObjectID) {
        self.number = number
        self.kind = kind
        self.base = base
    }
}

/// Preview-вкладка диффа файла коммита или PR/MR (только просмотр): одна на окно, следующий
/// выбор файла в логе или списке PR/MR заменяет её содержимое.
public struct CommitDiffTab: Hashable, Sendable {
    /// Коммит диффа; при мультивыборе — самый новый из выбранных, менявших файл; у PR/MR — голова.
    public var commit: ObjectID
    public var path: RepoPath
    /// Самый старый выбранный коммит, менявший файл; `nil` — дифф одного коммита.
    public var oldest: ObjectID?
    /// Прежний путь файла (мультивыбор и PR/MR).
    public var oldPath: RepoPath?
    /// Сколько коммитов выбрано в логе (1 — дифф одного коммита).
    public var count: Int
    /// PR/MR, из списка которого открыта вкладка; `nil` — вкладка из лога.
    public var pullRequest: PullRequestDiffOrigin?

    public init(
        commit: ObjectID, path: RepoPath, oldest: ObjectID? = nil, oldPath: RepoPath? = nil, count: Int = 1,
        pullRequest: PullRequestDiffOrigin? = nil
    ) {
        self.commit = commit
        self.path = path
        self.oldest = oldest
        self.oldPath = oldPath
        self.count = count
        self.pullRequest = pullRequest
    }

    /// Что показывает вьюер.
    public var source: DiffSource {
        if let pullRequest { .range(base: pullRequest.base, head: commit, path, oldPath: oldPath) }
        else if let oldest { .commitSpan(oldest: oldest, newest: commit, path, oldPath: oldPath) } else { .commit(commit, path) }
    }

    /// Заголовок вкладки: «<имя файла> @ <короткий sha>», «<имя файла> @ <N> commits» или
    /// «<имя файла> @ #<номер PR/MR>».
    public var title: String {
        if let pullRequest { return "\(path.fileName) @ #\(pullRequest.number)" }
        return oldest == nil
            ? "\(path.fileName) @ \(commit.short())"
            : String(localized: "\(path.fileName) @ \(count) commits", table: "Core", comment: "Diff tab title: file name, number of selected commits")
    }

    /// Подсказка вкладки: полный путь и коммит или PR/MR.
    public var toolTip: String {
        if let pullRequest { return "\(path.rawValue)\n\(pullRequest.kind.pullRequestAbbreviation) #\(pullRequest.number)" }
        guard let oldest else { return "\(path.rawValue)\n\(commit.hex)" }
        return "\(path.rawValue)\n\(oldest.short())…\(commit.short())"
    }
}
