import Foundation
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
        switch (action, operation) {
        case (.skip, _): String(localized: "Skip Commit", table: "Core", comment: "Button and failure title for the operation in progress")
        case (.continue, .none): String(localized: "Continue", table: "Core", comment: "Button and failure title for the operation in progress")
        case (.continue, .merge): String(localized: "Continue Merge", table: "Core", comment: "Button and failure title for the operation in progress")
        case (.continue, .rebase): String(localized: "Continue Rebase", table: "Core", comment: "Button and failure title for the operation in progress")
        case (.continue, .cherryPick): String(localized: "Continue Cherry-Pick", table: "Core", comment: "Button and failure title for the operation in progress")
        case (.continue, .revert): String(localized: "Continue Revert", table: "Core", comment: "Button and failure title for the operation in progress")
        case (.abort, .none): String(localized: "Abort", table: "Core", comment: "Button and failure title for the operation in progress")
        case (.abort, .merge): String(localized: "Abort Merge", table: "Core", comment: "Button and failure title for the operation in progress")
        case (.abort, .rebase): String(localized: "Abort Rebase", table: "Core", comment: "Button and failure title for the operation in progress")
        case (.abort, .cherryPick): String(localized: "Abort Cherry-Pick", table: "Core", comment: "Button and failure title for the operation in progress")
        case (.abort, .revert): String(localized: "Abort Revert", table: "Core", comment: "Button and failure title for the operation in progress")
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
        await perform(Self.acceptTitle(side), activity: Self.acceptActivity(side)) { repository in
            try await repository.resolveConflicts(resolutions)
            return Self.resolvedNotice(targets.count)
        }
    }

    /// Файлы исправлены вручную или агентом: записать как есть.
    public func markResolved(paths: [RepoPath]? = nil) async {
        let targets = targetFiles(paths)
        guard !targets.isEmpty else { return }
        await perform(String(localized: "Mark as resolved", table: "Core", comment: "Operation name in a failure title"), activity: String(localized: "Marking as resolved…", table: "Core", comment: "Activity")) { repository in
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
            case .continue: String(localized: "Continuing…", table: "Core", comment: "Activity")
            case .abort: String(localized: "Aborting…", table: "Core", comment: "Activity")
            case .skip: String(localized: "Skipping commit…", table: "Core", comment: "Activity")
            }
        await perform(title, activity: progress, stoppedOnConflicts: String(localized: "Stopped on conflicts in the next commit", table: "Core", comment: "Notice")) {
            repository in
            try await repository.control(operation, action)
            return repository.operation == .none ? Self.finishedNotice(operation, action) : String(localized: "Continued with the next commit", table: "Core", comment: "Notice")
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

    private static func acceptTitle(_ side: ConflictSide) -> String {
        switch side {
        case .yours: String(localized: "Accept Yours", table: "Core", comment: "Operation name in a failure title")
        case .theirs: String(localized: "Accept Theirs", table: "Core", comment: "Operation name in a failure title")
        }
    }

    private static func acceptActivity(_ side: ConflictSide) -> String {
        switch side {
        case .yours: String(localized: "Accepting yours…", table: "Core", comment: "Activity")
        case .theirs: String(localized: "Accepting theirs…", table: "Core", comment: "Activity")
        }
    }

    private static func resolvedNotice(_ count: Int) -> String {
        count == 1
            ? String(localized: "1 file resolved", table: "Core", comment: "Notice: exactly one file")
            : String(localized: "\(count) files resolved", table: "Core", comment: "Notice; plural")
    }

    private static func finishedNotice(_ operation: InProgressOperation, _ action: OperationControl) -> String {
        let aborted = action == .abort
        switch operation {
        case .none, .merge: return aborted ? String(localized: "Merge aborted", table: "Core", comment: "Notice after the operation in progress ended") : String(localized: "Merge completed", table: "Core", comment: "Notice after the operation in progress ended")
        case .rebase: return aborted ? String(localized: "Rebase aborted", table: "Core", comment: "Notice after the operation in progress ended") : String(localized: "Rebase completed", table: "Core", comment: "Notice after the operation in progress ended")
        case .cherryPick: return aborted ? String(localized: "Cherry-pick aborted", table: "Core", comment: "Notice after the operation in progress ended") : String(localized: "Cherry-pick completed", table: "Core", comment: "Notice after the operation in progress ended")
        case .revert: return aborted ? String(localized: "Revert aborted", table: "Core", comment: "Notice after the operation in progress ended") : String(localized: "Revert completed", table: "Core", comment: "Notice after the operation in progress ended")
        }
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
