import Observation

/// Панель конфликтов незавершённой операции (MVP, без 3-way редактора): список конфликтных
/// файлов, Accept Yours / Accept Theirs / Mark Resolved на выбранные файлы, Continue, Skip
/// (rebase, cherry-pick, revert) и Abort, промпт для агента.
///
/// Одна модель на панель окна. Одновременно идёт одно действие; результат — `notice` или
/// `failure` (диалог). Запись идёт через `Repository`, поэтому после каждой снимок перечитывается.
@MainActor
@Observable
public final class ConflictsModel {
    public let repository: Repository

    /// Выбранные в списке файлы.
    public var selection: Set<RepoPath> = []
    /// Подробности операции: ветка, цель, применяемый коммит; `nil` — не прочитаны или операции нет.
    public private(set) var details: InProgressOperationDetails?
    /// Идущее действие («Continuing rebase…»); `nil` — нет.
    public private(set) var activity: String?
    public private(set) var notice: String?
    public private(set) var failure: GitFailureMessage?

    public init(repository: Repository) {
        self.repository = repository
    }

    public var operation: InProgressOperation { repository.operation }

    /// Операция остановилась на конфликтах: идёт и есть конфликтные файлы (панель открывается сама).
    public static func isStopped(on repository: Repository) -> Bool {
        repository.operation != .none && !(repository.status?.conflicted.isEmpty ?? true)
    }

    /// Конфликтные файлы по пути.
    public var files: [ConflictFile] {
        let operation = operation
        return (repository.status?.conflicted ?? []).compactMap { entry in
            guard case .conflicted(let kind) = entry.kind else { return nil }
            return ConflictFile(
                path: entry.path, kind: kind, description: ConflictRules.description(of: kind, during: operation))
        }
        .sorted { $0.path < $1.path }
    }

    /// Заголовок: что за операция и над чем.
    public var headline: String {
        ConflictsSummary.headline(
            details: currentDetails, currentBranch: repository.status?.branch.name)
    }

    /// Выбранные файлы, которые ещё в конфликте (выбор мог устареть после обновления).
    public var selectedFiles: [ConflictFile] { files.filter { selection.contains($0.path) } }

    public var isBusy: Bool { activity != nil }
    public var canResolveSelection: Bool { !isBusy && !selectedFiles.isEmpty }
    /// Continue — когда конфликтов не осталось (git иначе откажет).
    public var canContinue: Bool { !isBusy && operation != .none && files.isEmpty && repository.status != nil }
    public var canSkip: Bool { !isBusy && [.rebase, .cherryPick, .revert].contains(operation) }
    public var canAbort: Bool { !isBusy && operation != .none }

    /// «Continue Rebase», «Abort Merge».
    public func title(for action: OperationControl) -> String {
        let verb: String =
            switch action {
            case .continue: "Continue"
            case .abort: "Abort"
            case .skip: "Skip Commit"
            }
        guard action != .skip else { return verb }
        switch operation {
        case .none: return verb
        case .merge: return "\(verb) Merge"
        case .rebase: return "\(verb) Rebase"
        case .cherryPick: return "\(verb) Cherry-Pick"
        case .revert: return "\(verb) Revert"
        }
    }

    public func dismissFailure() { failure = nil }
    public func dismissNotice() { notice = nil }

    /// Перечитать подробности операции; вызывать при смене `repository.revision`.
    public func refreshDetails() async {
        detailsGeneration += 1
        let generation = detailsGeneration
        guard operation != .none else {
            details = nil
            return
        }
        // Подробности — для заголовка и промпта: не прочитались — остаётся вид операции.
        let read = try? await repository.inProgressOperationDetails()
        // Чтение, начатое раньше другого, не перезаписывает более свежий результат.
        guard generation == detailsGeneration else { return }
        details = read
    }

    @ObservationIgnored private var detailsGeneration = 0

    // MARK: - Действия

    /// Взять сторону целиком для файлов `paths` (по умолчанию — выбранных).
    public func accept(_ side: ConflictSide, paths: [RepoPath]? = nil) async {
        let targets = targetFiles(paths)
        guard !targets.isEmpty else { return }
        let operation = operation
        let resolutions = targets.map { ($0.path, ConflictRules.resolution(for: $0.kind, accepting: side, during: operation)) }
        await perform("Accept \(side.title)", activity: "Accepting \(side.title.lowercased())…") { repository in
            try await repository.resolveConflicts(resolutions)
            return Self.resolvedNotice(targets.count)
        }
    }

    /// Файлы исправлены вручную или агентом: записать как есть.
    public func markResolved(paths: [RepoPath]? = nil) async {
        let targets = targetFiles(paths)
        guard !targets.isEmpty else { return }
        await perform("Mark as resolved", activity: "Marking as resolved…") { repository in
            try await repository.resolveConflicts(targets.map { ($0.path, .markResolved) })
            return Self.resolvedNotice(targets.count)
        }
    }

    public func control(_ action: OperationControl) async {
        let operation = operation
        guard operation != .none else { return }
        let title = title(for: action)
        let progress =
            switch action {
            case .continue: "Continuing…"
            case .abort: "Aborting…"
            case .skip: "Skipping commit…"
            }
        await perform(title, activity: progress, stoppedOnConflicts: "Stopped on conflicts in the next commit") {
            repository in
            try await repository.control(operation, action)
            return repository.operation == .none ? Self.finishedNotice(operation, action) : "Continued with the next commit"
        }
    }

    /// Промпт агенту по текущему состоянию.
    public var agentPrompt: String {
        ConflictAgentPrompt.make(
            repositoryPath: repository.root.path, details: currentDetails,
            currentBranch: repository.status?.branch.name, files: files)
    }

    // MARK: - Внутреннее

    /// Подробности, если прочитаны для текущей операции, иначе только вид операции.
    private var currentDetails: InProgressOperationDetails {
        if let details, details.operation == operation { return details }
        return InProgressOperationDetails(operation: operation)
    }

    private func targetFiles(_ paths: [RepoPath]?) -> [ConflictFile] {
        guard let paths else { return selectedFiles }
        let wanted = Set(paths)
        return files.filter { wanted.contains($0.path) }
    }

    private static func resolvedNotice(_ count: Int) -> String {
        count == 1 ? "1 file resolved" : "\(count) files resolved"
    }

    private static func finishedNotice(_ operation: InProgressOperation, _ action: OperationControl) -> String {
        let name = ConflictAgentPrompt.operationName(operation).capitalizedFirstLetter
        return action == .abort ? "\(name) aborted" : "\(name) completed"
    }

    /// `stoppedOnConflicts` — конфликт следующего шага не ошибка: панель снова покажет файлы.
    private func perform(
        _ operation: String, activity label: String, stoppedOnConflicts: String? = nil,
        _ body: @MainActor (Repository) async throws -> String
    ) async {
        guard activity == nil else { return }
        activity = label
        notice = nil
        failure = nil
        defer { activity = nil }
        do {
            notice = try await body(repository)
        } catch is CancellationError {
        } catch let error as GitError where error.kind == .conflicts && stoppedOnConflicts != nil {
            notice = stoppedOnConflicts
        } catch {
            failure = GitFailureMessage(operation: operation, error: error)
        }
        selection.formIntersection(files.map(\.path))
        await refreshDetails()
    }
}

extension String {
    fileprivate var capitalizedFirstLetter: String { prefix(1).uppercased() + dropFirst() }
}
