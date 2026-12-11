import Core
import Testing

/// Фейковый git для панели коммита: status задаётся тестом, записи операций копятся.
private actor CommitGitState {
    var status = WorkingTreeStatus(branch: BranchStatus(head: ObjectID("h0"), name: "main"), entries: [])
    var remotes: [Remote] = [Remote(name: "origin", fetchURL: "u", pushURL: "u")]
    var commits: [(CommitChangeSet, String, CommitOptions)] = []
    var pushes: [PushOptions] = []
    var unstaged: [[RepoPath]] = []
    var restored: [[RepoPath]] = []
    var commitError: GitError?
    var pushError: GitError?
    var log: [Commit] = []

    func set(_ value: WorkingTreeStatus) { status = value }
    func setCommitError(_ error: GitError?) { commitError = error }
    func setPushError(_ error: GitError?) { pushError = error }
    func setLog(_ commits: [Commit]) { log = commits }

    func commit(_ changes: CommitChangeSet, _ message: String, _ options: CommitOptions) throws -> ObjectID {
        if let commitError { throw commitError }
        commits.append((changes, message, options))
        let id = ObjectID("c\(commits.count)")
        let committed = Set(changes.paths)
        status = WorkingTreeStatus(
            branch: BranchStatus(head: id, name: status.branch.name, upstream: status.branch.upstream),
            entries: status.entries.filter { !committed.contains($0.path) })
        return id
    }

    func push(_ options: PushOptions) throws {
        if let pushError { throw pushError }
        pushes.append(options)
    }

    func unstage(_ paths: [RepoPath]) { unstaged.append(paths) }
    func restore(_ paths: [RepoPath]) { restored.append(paths) }
}

private struct CommitGit: GitClient {
    let state = CommitGitState()

    func status() async throws -> WorkingTreeStatus { await state.status }
    func inProgressOperation() async throws -> InProgressOperation { .none }
    func diff(_ target: DiffTarget, paths: [RepoPath], contextLines: Int) async throws -> [FileDiff] { [] }
    func content(of path: RepoPath, at version: FileVersion) async throws -> [UInt8] { [] }
    func log(_ query: LogQuery) async throws -> [Commit] { await state.log }
    func refs() async throws -> [Ref] { [] }
    func remotes() async throws -> [Remote] { await state.remotes }
    func stage(_ paths: [RepoPath]) async throws { Issue.record("panel must not stage into the user's index") }
    func unstage(_ paths: [RepoPath]) async throws { await state.unstage(paths) }
    func applyToIndex(_ patch: IndexPatch) async throws { Issue.record("panel must not patch the user's index") }
    func discardWorkingTreeChanges(_ paths: [RepoPath]) async throws { await state.restore(paths) }
    func commit(message: String, options: CommitOptions) async throws -> ObjectID {
        Issue.record("panel commits a change set, not the user's index")
        return ObjectID("x")
    }
    func commit(_ changes: CommitChangeSet, message: String, options: CommitOptions) async throws -> ObjectID {
        try await state.commit(changes, message, options)
    }
    func fetch(_ options: FetchOptions) async throws {}
    func pull(_ options: PullOptions) async throws {}
    func push(_ options: PushOptions) async throws { try await state.push(options) }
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
@Suite struct CommitWorkflowTests {
    private func makeWorkflow(
        _ entries: [StatusEntry], upstream: String? = "origin/main", store: InMemoryCommitMessageHistoryStore = .init()
    ) async -> (CommitGit, CommitWorkflow) {
        let git = CommitGit()
        await git.state.set(WorkingTreeStatus(
            branch: BranchStatus(head: ObjectID("h0"), name: "main", upstream: upstream), entries: entries))
        let repository = Repository(root: RepositoryRoot(path: "/repo"), git: git)
        await repository.refresh()
        return (git, CommitWorkflow(repository: repository, historyStore: store))
    }

    /// «Диск» редактора для тестов: сохранение несохранённых правок делает файл изменённым для git.
    private func makeWorkflowWithEditorBuffer(
        _ git: CommitGit, _ store: InMemoryCommitMessageHistoryStore = .init()
    ) async -> (CommitWorkflow, saves: () -> Int) {
        let repository = Repository(root: RepositoryRoot(path: "/repo"), git: git)
        await repository.refresh()
        var saves = 0
        let workflow = CommitWorkflow(repository: repository, historyStore: store, saveOpenFiles: {
            saves += 1
            await git.state.set(WorkingTreeStatus(
                branch: BranchStatus(head: ObjectID("h0"), name: "main"),
                entries: [StatusEntry(path: "buffer.txt", workTree: .modified)]))
            return []
        })
        return (workflow, { saves })
    }

    @Test func saveAndRefreshShowsFilesChangedOnlyInTheEditorBuffer() async {
        let git = CommitGit()
        let (workflow, saves) = await makeWorkflowWithEditorBuffer(git)
        #expect(workflow.tree.isEmpty)
        await workflow.saveAndRefresh()
        #expect(saves() == 1)
        #expect(workflow.tree.flatMap(\.files) == ["buffer.txt"])
        #expect(workflow.inclusion.included == ["buffer.txt"])
    }

    @Test func commitSavesEditorBufferFirstAndCommitsIt() async {
        let git = CommitGit()
        await git.state.set(WorkingTreeStatus(
            branch: BranchStatus(head: ObjectID("h0"), name: "main"),
            entries: [StatusEntry(path: "buffer.txt", workTree: .modified)]))
        let (workflow, saves) = await makeWorkflowWithEditorBuffer(git)
        workflow.message = "From buffer"
        await workflow.commit(push: false)
        #expect(saves() == 1)
        #expect(await git.state.commits.map(\.0.paths) == [["buffer.txt"]])
    }

    /// Редактор с файлом, который не удалось сохранить (`failed`): git видит изменённый файл со старым содержимым.
    private func makeWorkflowWithFailingSave(
        _ git: CommitGit, failed: [RepoPath] = ["buffer.txt"]
    ) async -> CommitWorkflow {
        await git.state.set(WorkingTreeStatus(
            branch: BranchStatus(head: ObjectID("h0"), name: "main"),
            entries: [StatusEntry(path: "buffer.txt", workTree: .modified)]))
        let repository = Repository(root: RepositoryRoot(path: "/repo"), git: git)
        await repository.refresh()
        return CommitWorkflow(
            repository: repository, historyStore: InMemoryCommitMessageHistoryStore(), saveOpenFiles: { failed })
    }

    @Test func commitDoesNotCommitStaleDiskContentWhenSaveFails() async {
        let git = CommitGit()
        let workflow = await makeWorkflowWithFailingSave(git, failed: ["buffer.txt", "other.txt"])
        workflow.message = "Stale"
        await workflow.commit(push: true)
        #expect(await git.state.commits.isEmpty)
        #expect(await git.state.pushes.isEmpty)
        #expect(workflow.outcome == .failed(message: "Could not save buffer.txt, other.txt; commit cancelled"))
        #expect(workflow.message == "Stale")
        #expect(!workflow.isBusy)
    }

    @Test func saveAndRefreshReportsSaveFailure() async {
        let git = CommitGit()
        let workflow = await makeWorkflowWithFailingSave(git)
        await workflow.saveAndRefresh()
        #expect(workflow.outcome == .failed(message: "Could not save buffer.txt"))
        // Панель всё равно показывает изменения, найденные git.
        #expect(workflow.tree.flatMap(\.files) == ["buffer.txt"])
    }

    @Test func commitIsBlockedWhileSaveAndRefreshIsRunning() async {
        let git = CommitGit()
        await git.state.set(WorkingTreeStatus(
            branch: BranchStatus(head: ObjectID("h0"), name: "main"),
            entries: [StatusEntry(path: "buffer.txt", workTree: .modified)]))
        let repository = Repository(root: RepositoryRoot(path: "/repo"), git: git)
        await repository.refresh()
        let workflow = CommitWorkflow(
            repository: repository, historyStore: InMemoryCommitMessageHistoryStore(),
            saveOpenFiles: { await Task.yield(); return [] })
        workflow.message = "Concurrent"
        #expect(workflow.canCommit)
        let refreshing = Task { await workflow.saveAndRefresh() }
        await Task.yield()
        #expect(workflow.isBusy)
        #expect(!workflow.canCommit)
        await workflow.commit(push: false)
        #expect(await git.state.commits.isEmpty)
        await refreshing.value
        #expect(!workflow.isBusy)
    }

    private let entries = [
        StatusEntry(path: "src/a.txt", workTree: .modified),
        StatusEntry(path: "src/b.txt", index: .modified),
        StatusEntry(path: "new.txt", kind: .untracked),
    ]

    @Test func commitsSelectedFilesAndRemembersMessage() async {
        let store = InMemoryCommitMessageHistoryStore()
        let (git, workflow) = await makeWorkflow(entries, store: store)
        #expect(workflow.tree.map(\.title) == ["Changes", "Unversioned Files"])
        #expect(workflow.inclusion.included == ["src/a.txt", "src/b.txt"])
        #expect(!workflow.canCommit)

        workflow.setIncluded(["src/b.txt"], false)
        workflow.setIncluded(["new.txt"], true)
        workflow.message = "Fix things\n"
        #expect(workflow.canCommit)
        await workflow.commit(push: false)

        let commits = await git.state.commits
        #expect(commits.count == 1)
        #expect(commits.first?.0.files.map(\.path) == ["new.txt", "src/a.txt"])
        #expect(commits.first?.1 == "Fix things\n")
        #expect(commits.first?.2 == CommitOptions())
        #expect(workflow.outcome == .committed(ObjectID("c1")))
        #expect(workflow.message.isEmpty)
        #expect(workflow.history.messages == ["Fix things"])
        #expect(store.loadMessages(for: RepositoryRoot(path: "/repo")) == ["Fix things"])
        // Незакоммиченный файл остался в дереве и выключенным.
        #expect(workflow.tree.flatMap(\.files) == ["src/b.txt"])
        #expect(workflow.inclusion.included.isEmpty)
        #expect(await git.state.pushes.isEmpty)
    }

    @Test func failedCommitKeepsMessageAndReportsError() async {
        let (git, workflow) = await makeWorkflow(entries)
        await git.state.setCommitError(GitError(kind: .commandFailed, message: "pre-commit hook failed"))
        workflow.message = "WIP"
        await workflow.commit(push: false)
        #expect(workflow.outcome == .failed(message: "pre-commit hook failed"))
        #expect(workflow.message == "WIP")
        #expect(workflow.history.messages.isEmpty)
        #expect(!workflow.isBusy)
    }

    @Test func commitAndPushWithoutUpstreamSetsIt() async {
        let (git, workflow) = await makeWorkflow(entries, upstream: nil)
        workflow.message = "Ship"
        await workflow.commit(push: true)
        #expect(await git.state.pushes == [PushOptions(remote: "origin", refspec: "main", setUpstream: true)])
        #expect(workflow.outcome == .committedAndPushed(ObjectID("c1")))
    }

    @Test func pushFailureStillReportsCommit() async {
        let (git, workflow) = await makeWorkflow(entries)
        await git.state.setPushError(GitError(kind: .pushRejected, message: "rejected"))
        workflow.message = "Ship"
        await workflow.commit(push: true)
        #expect(workflow.outcome == .pushFailed(ObjectID("c1"), message: "rejected"))
        #expect(workflow.message.isEmpty)
    }

    @Test func amendPrefillsLastMessageAndAllowsEmptySelection() async {
        let (git, workflow) = await makeWorkflow(entries)
        let signature = Signature(name: "t", email: "t@e", timestamp: 0)
        await git.state.setLog([Commit(id: ObjectID("h0"), parents: [], author: signature, committer: signature,
                                       subject: "Subject", body: "Body")])
        workflow.setIncluded(["src/a.txt", "src/b.txt"], false)
        await workflow.setAmend(true)
        #expect(workflow.message == "Subject\n\nBody")
        #expect(workflow.canCommit)
        await workflow.setAmend(false)
        #expect(workflow.message.isEmpty)

        workflow.message = "Typed"
        await workflow.setAmend(true)
        #expect(workflow.message == "Typed")
        await workflow.commit(push: false)
        let commits = await git.state.commits
        #expect(commits.first?.2.amend == true && commits.first?.0.isEmpty == true)
        #expect(!workflow.amend)
    }

    @Test func rollbackUnstagesAndRestoresButKeepsUntracked() async {
        let (git, workflow) = await makeWorkflow(entries)
        await workflow.rollback(["src/a.txt", "src/b.txt", "new.txt"])
        #expect(await git.state.unstaged == [["src/b.txt"]])
        #expect(await git.state.restored == [["src/a.txt", "src/b.txt"]])
        #expect(workflow.outcome == .rolledBack(count: 2))
    }

    @Test func conflictsBlockCommit() async {
        let (git, workflow) = await makeWorkflow(entries + [StatusEntry(path: "c.txt", kind: .conflicted(.bothModified))])
        workflow.message = "Try"
        #expect(workflow.blockedReason == "Resolve merge conflicts before committing")
        #expect(!workflow.canCommit)
        await workflow.commit(push: false)
        #expect(await git.state.commits.isEmpty)
    }

    @Test func rollbackCandidatesSkipUntracked() async {
        let (_, workflow) = await makeWorkflow(entries)
        #expect(workflow.rollbackCandidates(["src/a.txt", "new.txt", "missing.txt"]) == ["src/a.txt"])
    }

    @Test func syncFollowsRepositoryRevision() async {
        let (git, workflow) = await makeWorkflow(entries)
        await git.state.set(WorkingTreeStatus(branch: BranchStatus(head: ObjectID("h0"), name: "main"), entries: []))
        workflow.sync()
        #expect(workflow.tree.count == 2)
        await workflow.repository.refresh()
        workflow.sync()
        #expect(workflow.tree.isEmpty)
    }
}
