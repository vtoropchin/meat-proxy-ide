import Testing
@testable import Core

@Suite struct ConflictRulesTests {
    @Test func rebaseSwapsTheSidesOtherOperationsDoNot() {
        #expect(ConflictSide.yours.stage(during: .rebase) == .theirs)
        #expect(ConflictSide.theirs.stage(during: .rebase) == .ours)
        for operation in [InProgressOperation.merge, .cherryPick, .revert] {
            #expect(ConflictSide.yours.stage(during: operation) == .ours)
            #expect(ConflictSide.theirs.stage(during: operation) == .theirs)
        }
    }

    @Test(arguments: [
        // (вид, сторона, операция, ожидание)
        (ConflictKind.bothModified, ConflictSide.yours, InProgressOperation.merge, ConflictFileResolution.take(.ours)),
        (.bothModified, .yours, .rebase, .take(.theirs)),
        (.bothAdded, .theirs, .merge, .take(.theirs)),
        (.deletedByThem, .theirs, .merge, .delete),
        (.deletedByThem, .yours, .merge, .take(.ours)),
        (.deletedByThem, .yours, .rebase, .delete),
        (.deletedByUs, .yours, .merge, .delete),
        (.deletedByUs, .theirs, .merge, .take(.theirs)),
        (.addedByUs, .theirs, .merge, .delete),
        (.addedByThem, .theirs, .merge, .take(.theirs)),
        (.addedByThem, .yours, .merge, .delete),
        (.bothDeleted, .yours, .merge, .delete),
        (.bothDeleted, .theirs, .rebase, .delete),
    ])
    func wholeFileResolution(
        kind: ConflictKind, side: ConflictSide, operation: InProgressOperation, expected: ConflictFileResolution
    ) {
        #expect(ConflictRules.resolution(for: kind, accepting: side, during: operation) == expected)
    }

    @Test func descriptionsAreFromTheUsersPointOfView() {
        #expect(ConflictRules.description(of: .bothModified, during: .merge) == "Both modified")
        #expect(ConflictRules.description(of: .bothAdded, during: .rebase) == "Both added")
        #expect(ConflictRules.description(of: .bothDeleted, during: .merge) == "Both deleted")
        #expect(ConflictRules.description(of: .deletedByThem, during: .merge) == "Modified by you, deleted by them")
        // При rebase «them» git — коммит пользователя: удалил он.
        #expect(ConflictRules.description(of: .deletedByThem, during: .rebase) == "Deleted by you, modified by them")
        #expect(ConflictRules.description(of: .deletedByUs, during: .merge) == "Deleted by you, modified by them")
        #expect(ConflictRules.description(of: .addedByUs, during: .merge) == "Added by you")
        #expect(ConflictRules.description(of: .addedByThem, during: .merge) == "Added by them")
        #expect(ConflictRules.description(of: .addedByThem, during: .rebase) == "Added by you")
    }
}

@Suite struct ConflictAgentPromptTests {
    private let files = [
        ConflictFile(path: "src/a.swift", kind: .bothModified, description: "Both modified"),
        ConflictFile(path: "d.txt", kind: .deletedByThem, description: "Deleted by you, modified by them"),
    ]

    @Test func rebasePromptNamesOperationSidesFilesAndForbidsContinuing() {
        let details = InProgressOperationDetails(
            operation: .rebase, rebasingBranch: "feature",
            target: CommitSummary(id: ObjectID("1234567890ab"), subject: "main change"),
            applying: CommitSummary(id: ObjectID("abcdef123456"), subject: "feature change"))
        let prompt = ConflictAgentPrompt.make(
            repositoryPath: "/work/repo", details: details, currentBranch: nil, files: files)
        #expect(prompt.hasPrefix("Resolve the Git rebase conflicts in the repository at /work/repo."))
        #expect(prompt.contains("Rebasing feature onto 12345678 \"main change\"."))
        #expect(prompt.contains("Stopped while applying abcdef12 \"feature change\"."))
        #expect(prompt.contains("\"yours\" is the commit being replayed"))
        #expect(prompt.contains("- src/a.swift (both modified)"))
        #expect(prompt.contains("- d.txt (deleted by you, modified by them)"))
        #expect(prompt.contains("Do not run `git rebase --continue`"))
    }

    @Test func mergePromptHasNoRebaseNote() {
        let details = InProgressOperationDetails(
            operation: .merge, target: CommitSummary(id: ObjectID("1234567890ab"), subject: ""))
        let prompt = ConflictAgentPrompt.make(
            repositoryPath: "/r", details: details, currentBranch: "main", files: files)
        #expect(prompt.contains("Merging 12345678 into main."))
        #expect(!prompt.contains("being replayed"))
        #expect(!prompt.contains("Stopped while applying"))
        #expect(prompt.contains("`git merge --continue`"))
    }

    @Test func headlines() {
        #expect(ConflictsSummary.headline(details: .init(operation: .none), currentBranch: "main") == "No merge or rebase in progress")
        #expect(ConflictsSummary.headline(details: .init(operation: .rebase), currentBranch: nil) == "Rebasing detached HEAD")
        #expect(ConflictsSummary.headline(details: .init(operation: .merge), currentBranch: "main") == "Merging changes into main")
        #expect(
            ConflictsSummary.headline(
                details: .init(operation: .cherryPick, applying: CommitSummary(id: ObjectID("ffffffff00"), subject: "fix")),
                currentBranch: "main") == "Cherry-picking ffffffff \"fix\" onto main")
        #expect(ConflictsSummary.headline(details: .init(operation: .revert), currentBranch: "dev") == "Reverting a commit on dev")
    }
}

// MARK: - Модель

private actor ConflictGitState {
    var operation: InProgressOperation = .rebase
    var entries: [StatusEntry] = [
        StatusEntry(path: "b.txt", kind: .conflicted(.deletedByThem)),
        StatusEntry(path: "a.txt", kind: .conflicted(.bothModified)),
        StatusEntry(path: "clean.txt", workTree: .modified),
    ]
    var resolved: [(RepoPath, ConflictFileResolution)] = []
    var controls: [(InProgressOperation, OperationControl)] = []
    var controlError: GitError?
    var resolveError: GitError?

    func resolve(_ path: RepoPath, _ resolution: ConflictFileResolution) throws {
        if let resolveError { throw resolveError }
        resolved.append((path, resolution))
        entries.removeAll { $0.path == path }
    }

    func control(_ operation: InProgressOperation, _ action: OperationControl) throws {
        controls.append((operation, action))
        if let error = controlError { throw error }
        self.operation = .none
    }

    func set(controlError: GitError?) { self.controlError = controlError }
    func set(resolveError: GitError?) { self.resolveError = resolveError }
}

private struct ConflictGit: GitClient {
    let state = ConflictGitState()

    func status() async throws -> WorkingTreeStatus {
        WorkingTreeStatus(branch: BranchStatus(head: ObjectID("h"), name: nil), entries: await state.entries)
    }
    func inProgressOperation() async throws -> InProgressOperation { await state.operation }
    func inProgressOperationDetails() async throws -> InProgressOperationDetails {
        InProgressOperationDetails(
            operation: await state.operation, rebasingBranch: "feature",
            target: CommitSummary(id: ObjectID("0123456789"), subject: "main change"))
    }
    func resolveConflict(_ path: RepoPath, _ resolution: ConflictFileResolution) async throws {
        try await state.resolve(path, resolution)
    }
    func diff(_ target: DiffTarget, paths: [RepoPath], contextLines: Int) async throws -> [FileDiff] { [] }
    func content(of path: RepoPath, at version: FileVersion) async throws -> [UInt8] { [] }
    func log(_ query: LogQuery) async throws -> [Commit] { [] }
    func refs() async throws -> [Ref] { [] }
    func remotes() async throws -> [Remote] { [] }
    func stage(_ paths: [RepoPath]) async throws {}
    func unstage(_ paths: [RepoPath]) async throws {}
    func applyToIndex(_ patch: IndexPatch) async throws {}
    func discardWorkingTreeChanges(_ paths: [RepoPath]) async throws {}
    func commit(message: String, options: CommitOptions) async throws -> ObjectID { ObjectID("0") }
    func commit(_ changes: CommitChangeSet, message: String, options: CommitOptions) async throws -> ObjectID { ObjectID("0") }
    func fetch(_ options: FetchOptions) async throws {}
    func pull(_ options: PullOptions) async throws {}
    func push(_ options: PushOptions) async throws {}
    func checkout(_ target: CheckoutTarget) async throws {}
    func createBranch(_ name: String, startPoint: String?) async throws {}
    func deleteBranch(_ name: String, force: Bool) async throws {}
    func merge(_ revision: String, options: MergeOptions) async throws {}
    func rebase(onto revision: String) async throws {}
    func control(_ operation: InProgressOperation, _ action: OperationControl) async throws {
        try await state.control(operation, action)
    }
    func cherryPick(_ commit: ObjectID, mainline: Int?) async throws {}
    func revert(_ commit: ObjectID, mainline: Int?) async throws {}
}

@MainActor
@Suite struct ConflictsModelTests {
    private let git = ConflictGit()

    private func makeModel() async -> ConflictsModel {
        let repository = Repository(root: RepositoryRoot(path: "/tmp/conflicts"), git: git)
        await repository.refresh()
        let model = ConflictsModel(repository: repository)
        await model.refreshDetails()
        return model
    }

    @Test func listsOnlyConflictedFilesSortedWithUserSideDescriptions() async {
        let model = await makeModel()
        #expect(model.files.map(\.path) == ["a.txt", "b.txt"])
        #expect(model.files.map(\.description) == ["Both modified", "Deleted by you, modified by them"])
        #expect(model.headline == "Rebasing feature onto 01234567 \"main change\"")
        #expect(model.title(for: .continue) == "Continue Rebase")
        #expect(model.title(for: .abort) == "Abort Rebase")
        #expect(model.title(for: .skip) == "Skip Commit")
    }

    @Test func acceptYoursDuringRebaseTakesGitTheirsOrDeletes() async {
        let model = await makeModel()
        #expect(!model.canResolveSelection)
        model.selection = ["a.txt", "b.txt"]
        #expect(model.canResolveSelection)
        await model.accept(.yours)
        let resolved = await git.state.resolved
        #expect(resolved.map(\.0) == ["a.txt", "b.txt"])
        #expect(resolved.map(\.1) == [.take(.theirs), .delete])
        #expect(model.notice == "2 files resolved")
        #expect(model.files.isEmpty)
        #expect(model.selection.isEmpty)
    }

    @Test func continueIsAllowedOnlyWithoutConflicts() async {
        let model = await makeModel()
        #expect(!model.canContinue)
        #expect(model.canAbort)
        #expect(model.canSkip)
        await model.markResolved(paths: ["a.txt", "b.txt", "clean.txt"])
        #expect(await git.state.resolved.map(\.1) == [.markResolved, .markResolved])
        #expect(model.canContinue)

        await model.control(.continue)
        #expect(await git.state.controls.map(\.1) == [.continue])
        #expect(model.notice == "Rebase completed")
        #expect(model.operation == .none)
        #expect(model.details == nil)
        #expect(!model.canAbort)
    }

    @Test func conflictsOnContinueAreANoticeOtherErrorsAFailure() async {
        let model = await makeModel()
        await git.state.set(controlError: GitError(kind: .conflicts, arguments: ["rebase", "--continue"], message: "CONFLICT"))
        await model.control(.continue)
        #expect(model.failure == nil)
        #expect(model.notice == "Stopped on conflicts in the next commit")

        await git.state.set(controlError: GitError(kind: .indexLocked, arguments: ["rebase", "--abort"], message: "index.lock"))
        await model.control(.abort)
        #expect(model.failure?.title == "Abort Rebase failed")
        #expect(model.failure?.kind == .indexLocked)
        model.dismissFailure()
        #expect(model.failure == nil)
    }

    @Test func resolveFailureIsShownAndConflictsStay() async {
        let model = await makeModel()
        await git.state.set(resolveError: GitError(kind: .commandFailed, arguments: ["checkout"], message: "boom"))
        await model.accept(.theirs, paths: ["a.txt"])
        #expect(model.failure?.title == "Accept Theirs failed")
        #expect(model.files.count == 2)
    }

    @Test func stoppedMeansAnOperationWithConflictedFiles() async {
        let model = await makeModel()
        #expect(ConflictsModel.isStopped(on: model.repository))
        await model.markResolved(paths: ["a.txt", "b.txt"])
        #expect(!ConflictsModel.isStopped(on: model.repository))
    }

    @Test func agentPromptUsesTheRepositoryAndFiles() async {
        let model = await makeModel()
        let prompt = model.agentPrompt
        #expect(prompt.contains("/tmp/conflicts"))
        #expect(prompt.contains("- a.txt (both modified)"))
        #expect(!prompt.contains("clean.txt"))
    }
}
