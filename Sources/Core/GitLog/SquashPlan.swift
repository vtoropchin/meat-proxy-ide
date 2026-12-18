/// Почему Squash Commits недоступен.
public enum SquashUnavailability: Error, Equatable, Sendable {
    case notEnoughCommits
    case detachedHead
    case operationInProgress
    /// HEAD не читается в логе (другая ветка в фильтре, лог обрезан или ещё не прочитан).
    case headNotInHistory
    case notOnFirstParentChain
    case notContiguous
    case containsMerge
}

/// План Squash Commits: что объединяется и что пересоздаётся после.
public struct SquashPlan: Equatable, Sendable {
    public var branchRef: String
    public var head: ObjectID
    /// Объединяемые коммиты, от старого к новому.
    public var squashed: [Commit]
    /// Коммиты между отрезком и HEAD, от старого к новому.
    public var descendants: [ObjectID]

    public init(branchRef: String, head: ObjectID, squashed: [Commit], descendants: [ObjectID]) {
        self.branchRef = branchRef
        self.head = head
        self.squashed = squashed
        self.descendants = descendants
    }

    /// Сообщения объединяемых коммитов от старого к новому через пустую строку.
    public var defaultMessage: String {
        squashed.map { $0.fullMessage.trimmingWhitespace() }.filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    public func request(message: String) -> SquashRequest {
        SquashRequest(
            branchRef: branchRef, expectedHead: head, squashed: squashed.map(\.id), descendants: descendants,
            message: message)
    }
}

/// Правило доступности Squash Commits (решение C3): ≥ 2 выбранных коммита образуют непрерывный
/// отрезок цепочки первых родителей от HEAD; ни они, ни коммиты между ним и HEAD — не merge.
/// Смежность проверяется по истории, а не по видимым строкам лога.
public enum SquashPlanner {
    public static func plan(
        selected: Set<ObjectID>, branch: String?, head: ObjectID?, operation: InProgressOperation,
        commit: (ObjectID) -> Commit?
    ) -> Result<SquashPlan, SquashUnavailability> {
        guard selected.count >= 2 else { return .failure(.notEnoughCommits) }
        guard let branch else { return .failure(.detachedHead) }
        guard operation == .none else { return .failure(.operationInProgress) }
        guard let head, commit(head) != nil else { return .failure(.headNotInHistory) }
        // Цепочка первых родителей от HEAD, пока коммиты читаются.
        var chain: [Commit] = []
        var cursor: ObjectID? = head
        var seen: Set<ObjectID> = []
        while let id = cursor, let next = commit(id), seen.insert(id).inserted {
            chain.append(next)
            cursor = next.parents.first
        }
        let positions = chain.indices.filter { selected.contains(chain[$0].id) }
        guard positions.count == selected.count, let first = positions.first, let last = positions.last else {
            return .failure(.notOnFirstParentChain)
        }
        guard last - first + 1 == positions.count else { return .failure(.notContiguous) }
        guard !chain[0...last].contains(where: \.isMerge) else { return .failure(.containsMerge) }
        return .success(SquashPlan(
            branchRef: "refs/heads/" + branch, head: head,
            squashed: chain[first...last].reversed(),
            descendants: chain[..<first].reversed().map(\.id)))
    }
}
