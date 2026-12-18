import Observation

/// Модель открытого репозитория — единый источник состояния для UI.
///
/// Хранит снимок, который нужен всем панелям одновременно (status, ссылки, незавершённая
/// операция), и обновляет его через порт `GitClient`. Изменяющие операции идут только через
/// модель: после каждой снимок перечитывается. Объёмные данные по запросу (дифф, лог,
/// содержимое файлов, remote) панели читают через `reader` — срез портов только для чтения.
///
/// Наблюдение — Observation (`@Observable`): SwiftUI-вью перерисовываются по изменённым свойствам.
@MainActor
@Observable
public final class Repository {
    public let root: RepositoryRoot
    /// Чтение диффа, лога, содержимого, ссылок и remote. Записи здесь нет: запись идёт
    /// методами модели, чтобы снимок обновился.
    public var reader: any RepositoryReading { git }

    @ObservationIgnored private let git: any GitClient

    /// Последний прочитанный status; `nil` до первого обновления.
    public private(set) var status: WorkingTreeStatus?
    public private(set) var refs: [Ref] = []
    public private(set) var operation: InProgressOperation = .none
    /// Ошибка последнего обновления; сбрасывается успешным обновлением.
    public private(set) var refreshError: GitError?
    public private(set) var isRefreshing = false
    /// Растёт после каждого успешного обновления: панели с кэшем (дифф, лог) сравнивают его.
    public private(set) var revision = 0

    @ObservationIgnored private var requested = 0
    @ObservationIgnored private var completed = 0
    @ObservationIgnored private var inFlight: Task<Void, Never>?

    public init(root: RepositoryRoot, git: any GitClient) {
        self.root = root
        self.git = git
    }

    /// Перечитать состояние. Гарантия: по возвращении снимок прочитан после вызова.
    /// Частые вызовы (наблюдатель FSEvents) склеиваются: одновременно идёт не больше одного
    /// чтения, а все запросы, пришедшие за время чтения, обслуживает одно следующее.
    public func refresh() async {
        requested += 1
        let target = requested
        while completed < target {
            if let running = inFlight {
                await running.value
                continue
            }
            let generation = requested
            isRefreshing = true
            let task = Task { [git] in
                let result = await Self.load(git)
                self.apply(result)
                self.completed = generation
                self.inFlight = nil
                self.isRefreshing = false
            }
            inFlight = task
            await task.value
        }
    }

    // MARK: - Изменяющие операции (после каждой — refresh)

    public func stage(_ paths: [RepoPath]) async throws {
        try await mutate { try await $0.stage(paths) }
    }

    public func unstage(_ paths: [RepoPath]) async throws {
        try await mutate { try await $0.unstage(paths) }
    }

    public func applyToIndex(_ patch: IndexPatch) async throws {
        try await mutate { try await $0.applyToIndex(patch) }
    }

    public func discardWorkingTreeChanges(_ paths: [RepoPath]) async throws {
        try await mutate { try await $0.discardWorkingTreeChanges(paths) }
    }

    @discardableResult
    public func commit(message: String, options: CommitOptions = CommitOptions()) async throws -> ObjectID {
        try await mutate { try await $0.commit(message: message, options: options) }
    }

    /// Коммит выбранных изменений без изменения индекса пользователя (панель коммита).
    @discardableResult
    public func commit(
        _ changes: CommitChangeSet, message: String, options: CommitOptions = CommitOptions()
    ) async throws -> ObjectID {
        try await mutate { try await $0.commit(changes, message: message, options: options) }
    }

    public func fetch(_ options: FetchOptions = FetchOptions()) async throws {
        try await mutate { try await $0.fetch(options) }
    }

    public func pull(_ options: PullOptions = PullOptions()) async throws {
        try await mutate { try await $0.pull(options) }
    }

    public func push(_ options: PushOptions = PushOptions()) async throws {
        try await mutate { try await $0.push(options) }
    }

    public func checkout(_ target: CheckoutTarget) async throws {
        try await mutate { try await $0.checkout(target) }
    }

    public func createBranch(_ name: String, startPoint: String? = nil) async throws {
        try await mutate { try await $0.createBranch(name, startPoint: startPoint) }
    }

    public func deleteBranch(_ name: String, force: Bool = false) async throws {
        try await mutate { try await $0.deleteBranch(name, force: force) }
    }

    public func renameBranch(_ name: String, to newName: String) async throws {
        try await mutate { try await $0.renameBranch(name, to: newName) }
    }

    public func merge(_ revision: String, options: MergeOptions = MergeOptions()) async throws {
        try await mutate { try await $0.merge(revision, options: options) }
    }

    public func rebase(onto revision: String) async throws {
        try await mutate { try await $0.rebase(onto: revision) }
    }

    public func control(_ operation: InProgressOperation, _ action: OperationControl) async throws {
        try await mutate { try await $0.control(operation, action) }
    }

    /// Cherry-pick коммита; у merge-коммита изменения берутся относительно первого родителя.
    public func cherryPick(_ commit: Commit) async throws {
        try await mutate { try await $0.cherryPick(commit.id, mainline: commit.isMerge ? 1 : nil) }
    }

    /// Revert коммита; у merge-коммита откатываются изменения относительно первого родителя.
    public func revert(_ commit: Commit) async throws {
        try await mutate { try await $0.revert(commit.id, mainline: commit.isMerge ? 1 : nil) }
    }

    /// Объединить коммиты текущей ветки в один (индекс и рабочее дерево не меняются).
    @discardableResult
    public func squash(_ request: SquashRequest) async throws -> SquashResult {
        try await mutate { try await $0.squash(request) }
    }

    /// Достижим ли коммит из remote-веток (чтение).
    public func isPublished(_ commit: ObjectID) async throws -> Bool {
        try await git.isPublished(commit)
    }

    /// Разрешить конфликтные файлы по одному, затем одно обновление. Ошибка на файле
    /// останавливает остальные; уже разрешённые остаются разрешёнными.
    public func resolveConflicts(_ resolutions: [(RepoPath, ConflictFileResolution)]) async throws {
        try await mutate { git in
            for (path, resolution) in resolutions {
                try await git.resolveConflict(path, resolution)
            }
        }
    }

    /// Подробности незавершённой операции (ветка, цель, применяемый коммит) — только чтение.
    public func inProgressOperationDetails() async throws -> InProgressOperationDetails {
        try await git.inProgressOperationDetails()
    }

    // MARK: - Внутреннее

    /// Операция, затем обновление — и при успехе, и при ошибке (частично выполненный
    /// merge/pull меняет состояние даже при неудаче).
    private func mutate<T: Sendable>(_ operation: @Sendable (any GitClient) async throws -> T) async throws -> T {
        do {
            let value = try await operation(git)
            await refresh()
            return value
        } catch {
            await refresh()
            throw error
        }
    }

    private struct Snapshot: Sendable {
        var status: WorkingTreeStatus
        var refs: [Ref]
        var operation: InProgressOperation
    }

    private nonisolated static func load(_ git: any GitClient) async -> Result<Snapshot, GitError>? {
        do {
            async let status = git.status()
            async let refs = git.refs()
            async let operation = git.inProgressOperation()
            return .success(Snapshot(status: try await status, refs: try await refs, operation: try await operation))
        } catch let error as GitError {
            return .failure(error)
        } catch is CancellationError {
            return nil
        } catch {
            return .failure(GitError(kind: .commandFailed, message: String(describing: error)))
        }
    }

    private func apply(_ result: Result<Snapshot, GitError>?) {
        switch result {
        case nil:
            break
        case .success(let snapshot):
            if status != snapshot.status { status = snapshot.status }
            if refs != snapshot.refs { refs = snapshot.refs }
            if operation != snapshot.operation { operation = snapshot.operation }
            refreshError = nil
            revision += 1
        case .failure(let error):
            refreshError = error
        }
    }
}
