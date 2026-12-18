import Observation

/// Диалог Squash Commits: редактируемое сообщение, предупреждение об уже отправленных коммитах
/// и запуск объединения через `GitLogModel`.
@MainActor
@Observable
public final class SquashDialogModel {
    public let plan: SquashPlan
    /// Сообщение нового коммита; по умолчанию — сообщения выбранных от старого к новому.
    public var message: String
    /// Хоть один коммит плана уже на remote (после `load()`): потребуется force push.
    public private(set) var isPublished = false
    public private(set) var isRunning = false
    public private(set) var failure: GitFailureMessage?

    @ObservationIgnored private let log: GitLogModel

    public init(plan: SquashPlan, log: GitLogModel) {
        self.plan = plan
        self.log = log
        message = plan.defaultMessage
    }

    /// Squash недоступен при пустом сообщении и пока идёт операция.
    public var canSquash: Bool {
        !isRunning && message.contains(where: { !$0.isWhitespace })
    }

    /// Проверить, отправлены ли коммиты.
    public func load() async {
        isPublished = await log.isPublished(plan)
    }

    /// Объединить коммиты. `true` — готово; иначе `failure` описывает ошибку, история не меняется.
    public func squash() async -> Bool {
        guard canSquash else { return false }
        isRunning = true
        failure = nil
        defer { isRunning = false }
        do {
            try await log.squash(plan, message: message)
            return true
        } catch is CancellationError {
            return false
        } catch {
            failure = GitFailureMessage(
                operation: String(localized: "Squash", table: "Core", comment: "Operation name in a failure title: squash commits"),
                error: error)
            return false
        }
    }
}
