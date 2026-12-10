import Core
import Testing

/// Фейковый git: отдаёт заданный status, считает вызовы, умеет держать чтение до сигнала.
private actor FakeGitState {
    var status = WorkingTreeStatus(branch: BranchStatus(name: "main"), entries: [])
    var refs: [Ref] = []
    var operation: InProgressOperation = .none
    var statusCalls = 0
    var failNextStatus: GitError?
    var staged: [[RepoPath]] = []
    var gate: CheckedContinuation<Void, Never>?
    var holdReads = false
    var waitingReads = 0

    func setStatus(_ value: WorkingTreeStatus) { status = value }
    func setFailure(_ error: GitError?) { failNextStatus = error }
    func setHold(_ value: Bool) { holdReads = value }
    func recordStage(_ paths: [RepoPath]) { staged.append(paths) }

    func readStatus() async throws -> WorkingTreeStatus {
        statusCalls += 1
        if holdReads {
            waitingReads += 1
            await withCheckedContinuation { gate = $0 }
        }
        if let error = failNextStatus {
            failNextStatus = nil
            throw error
        }
        return status
    }

    func release() {
        holdReads = false
        gate?.resume()
        gate = nil
    }
}

private struct FakeGit: GitClient {
    let state = FakeGitState()

    func status() async throws -> WorkingTreeStatus { try await state.readStatus() }
    func inProgressOperation() async throws -> InProgressOperation { await state.operation }
    func diff(_ target: DiffTarget, paths: [RepoPath], contextLines: Int) async throws -> [FileDiff] { [] }
    func content(of path: RepoPath, at version: FileVersion) async throws -> [UInt8] { [] }
    func log(_ query: LogQuery) async throws -> [Commit] { [] }
    func refs() async throws -> [Ref] { await state.refs }
    func remotes() async throws -> [Remote] { [] }
    func stage(_ paths: [RepoPath]) async throws { await state.recordStage(paths) }
    func unstage(_ paths: [RepoPath]) async throws {}
    func applyToIndex(_ patch: IndexPatch) async throws {}
    func discardWorkingTreeChanges(_ paths: [RepoPath]) async throws {}
    func commit(message: String, options: CommitOptions) async throws -> ObjectID {
        throw GitError(kind: .nothingToCommit, arguments: ["commit"], exitCode: 1, message: "nothing to commit")
    }
    func fetch(_ options: FetchOptions) async throws {}
    func pull(_ options: PullOptions) async throws {}
    func push(_ options: PushOptions) async throws {}
    func checkout(_ target: CheckoutTarget) async throws {}
    func createBranch(_ name: String, startPoint: String?) async throws {}
    func deleteBranch(_ name: String, force: Bool) async throws {}
    func merge(_ revision: String, options: MergeOptions) async throws {}
    func rebase(onto revision: String) async throws {}
    func control(_ operation: InProgressOperation, _ action: OperationControl) async throws {}
    func cherryPick(_ commit: ObjectID, mainline: Int?) async throws {}
    func revert(_ commit: ObjectID, mainline: Int?) async throws {}
}

@MainActor
@Suite struct RepositoryTests {
    private let modified = WorkingTreeStatus(
        branch: BranchStatus(name: "main"), entries: [StatusEntry(path: "a.txt", workTree: .modified)])

    @Test func refreshLoadsSnapshot() async {
        let git = FakeGit()
        await git.state.setStatus(modified)
        let repository = Repository(root: RepositoryRoot(path: "/r"), git: git)
        #expect(repository.status == nil && repository.revision == 0)

        await repository.refresh()

        #expect(repository.status == modified)
        #expect(repository.revision == 1)
        #expect(!repository.isRefreshing)
        #expect(repository.root.name == "r")
    }

    @Test func refreshErrorIsKeptUntilNextSuccess() async {
        let git = FakeGit()
        let repository = Repository(root: RepositoryRoot(path: "/r"), git: git)
        await repository.refresh()
        await git.state.setFailure(GitError(kind: .indexLocked))

        await repository.refresh()
        #expect(repository.refreshError?.kind == .indexLocked)
        #expect(repository.status != nil, "прежний снимок сохраняется")
        #expect(repository.revision == 1)

        await repository.refresh()
        #expect(repository.refreshError == nil)
        #expect(repository.revision == 2)
    }

    @Test func concurrentRefreshesAreCoalesced() async {
        let git = FakeGit()
        let repository = Repository(root: RepositoryRoot(path: "/r"), git: git)
        await git.state.setHold(true)

        // Первое чтение висит; за это время приходят ещё пять запросов.
        let first = Task { await repository.refresh() }
        while await git.state.waitingReads == 0 { await Task.yield() }
        await git.state.setStatus(modified)
        let rest = (0..<5).map { _ in Task { await repository.refresh() } }
        for _ in 0..<20 { await Task.yield() }
        await git.state.release()

        await first.value
        for task in rest { await task.value }

        // Одно зависшее чтение + одно общее для всех пяти.
        #expect(await git.state.statusCalls == 2)
        #expect(repository.status == modified, "последний снимок прочитан после последнего запроса")
    }

    @Test func mutationRefreshesAfterSuccessAndFailure() async throws {
        let git = FakeGit()
        let repository = Repository(root: RepositoryRoot(path: "/r"), git: git)
        try await repository.stage(["a.txt"])
        #expect(await git.state.staged == [["a.txt"]])
        #expect(repository.revision == 1)

        await #expect {
            try await repository.commit(message: "x")
        } throws: { ($0 as? GitError)?.kind == .nothingToCommit }
        #expect(repository.revision == 2)
    }
}
