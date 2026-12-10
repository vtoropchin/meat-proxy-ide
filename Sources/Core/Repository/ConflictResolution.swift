/// Сторона конфликта в терминах git: стадия 2 (`--ours`) или 3 (`--theirs`) индекса.
///
/// При rebase git «ours» — ветка, на которую переносят (upstream), «theirs» — переносимый
/// коммит пользователя. Пользовательские «Yours/Theirs» переводит `ConflictSide.stage(during:)`.
public enum ConflictStage: Equatable, Sendable {
    case ours
    case theirs
}

/// Как разрешить один конфликтный файл.
public enum ConflictFileResolution: Equatable, Sendable {
    /// Взять версию стадии целиком и отметить файл разрешённым (`checkout --ours|--theirs` + `add`).
    case take(ConflictStage)
    /// Принять удаление: убрать файл из индекса и рабочего дерева (`rm`).
    case delete
    /// Файл уже исправлен вручную (или агентом): записать в индекс как есть, отсутствующий —
    /// как удалённый (`add -A`).
    case markResolved
}

/// Коммит, кратко: для заголовка панели конфликтов и промпта агенту.
public struct CommitSummary: Equatable, Sendable {
    public var id: ObjectID
    public var subject: String

    public init(id: ObjectID, subject: String) {
        self.id = id
        self.subject = subject
    }
}

/// Подробности незавершённой операции — то, что нужно, чтобы объяснить конфликт.
public struct InProgressOperationDetails: Equatable, Sendable {
    public var operation: InProgressOperation
    /// Rebase: переносимая ветка (короткое имя); `nil` — rebase detached HEAD или другая операция.
    public var rebasingBranch: String?
    /// Merge: вливаемый коммит (`MERGE_HEAD`); rebase: коммит, на который переносят (`onto`).
    public var target: CommitSummary?
    /// Коммит, который применялся при остановке: rebase (`REBASE_HEAD`), cherry-pick, revert.
    public var applying: CommitSummary?

    public init(
        operation: InProgressOperation, rebasingBranch: String? = nil, target: CommitSummary? = nil,
        applying: CommitSummary? = nil
    ) {
        self.operation = operation
        self.rebasingBranch = rebasingBranch
        self.target = target
        self.applying = applying
    }
}
