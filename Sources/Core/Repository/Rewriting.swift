import Foundation

/// Запрос на объединение коммитов текущей ветки в один (Squash Commits).
public struct SquashRequest: Equatable, Sendable {
    /// Полное имя ветки (`refs/heads/main`): обновляется только она.
    public var branchRef: String
    /// HEAD ветки, на котором построен план; другое значение ссылки — ошибка, история не меняется.
    public var expectedHead: ObjectID
    /// Объединяемые коммиты, от старого к новому: непрерывный отрезок первых родителей.
    public var squashed: [ObjectID]
    /// Коммиты между отрезком и HEAD, от старого к новому: пересоздаются на новом коммите.
    public var descendants: [ObjectID]
    public var message: String

    public init(
        branchRef: String, expectedHead: ObjectID, squashed: [ObjectID], descendants: [ObjectID], message: String
    ) {
        self.branchRef = branchRef
        self.expectedHead = expectedHead
        self.squashed = squashed
        self.descendants = descendants
        self.message = message
    }
}

/// Итог Squash: новый объединённый коммит и новая вершина ветки.
public struct SquashResult: Equatable, Sendable {
    public var squashCommit: ObjectID
    public var newHead: ObjectID

    public init(squashCommit: ObjectID, newHead: ObjectID) {
        self.squashCommit = squashCommit
        self.newHead = newHead
    }
}

/// Переписывание истории текущей ветки без изменения индекса и рабочего дерева.
public protocol CommitRewriting: Sendable {
    /// Достижим ли коммит из какой-либо remote-ветки (`refs/remotes/*`, включая upstream).
    func isPublished(_ commit: ObjectID) async throws -> Bool
    /// Объединить отрезок в один коммит и пересоздать потомков до HEAD; ссылка ветки
    /// сдвигается с проверкой прежнего значения. Дерево HEAD не меняется.
    func squash(_ request: SquashRequest) async throws -> SquashResult
}

extension CommitRewriting {
    /// Реализация по умолчанию — для тестовых фейков `GitClient`; адаптер Git её переопределяет.
    public func isPublished(_ commit: ObjectID) async throws -> Bool { false }

    public func squash(_ request: SquashRequest) async throws -> SquashResult {
        throw GitError(kind: .commandFailed, arguments: ["squash"], message: String(localized: "squash is not supported", table: "Core", comment: "Error: the git adapter lacks this operation"))
    }
}
