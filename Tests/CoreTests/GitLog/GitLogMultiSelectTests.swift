import Core
import Testing

private actor MultiState {
    var history: [Commit] = []
    var files: [ObjectID: [FileDiff]] = [:]
    var head: ObjectID?
    var operation: InProgressOperation = .none
    var squashRequests: [SquashRequest] = []
    var squashError: GitError?
    var squashResult = SquashResult(squashCommit: ObjectID("s"), newHead: ObjectID("s"))
    var published = false
    var publishedError: GitError?

    func set(history: [Commit], head: String?) {
        self.history = history
        self.head = head.map(ObjectID.init)
    }
    func set(files: [ObjectID: [FileDiff]]) { self.files = files }
    func set(operation: InProgressOperation) { self.operation = operation }
    func set(squashError: GitError?) { self.squashError = squashError }
    func set(published: Bool) { self.published = published }
    func set(publishedError: GitError?) { self.publishedError = publishedError }
    func set(squashResult: SquashResult, history: [Commit], head: String) {
        self.squashResult = squashResult
        self.history = history
        self.head = ObjectID(head)
    }
    func recordSquash(_ request: SquashRequest) throws -> SquashResult {
        squashRequests.append(request)
        if let squashError { throw squashError }
        return squashResult
    }
}

private struct MultiGit: GitClient {
    let state = MultiState()

    func status() async throws -> WorkingTreeStatus {
        WorkingTreeStatus(branch: BranchStatus(head: await state.head, name: "main"), entries: [])
    }
    func inProgressOperation() async throws -> InProgressOperation { await state.operation }
    func diff(_ target: DiffTarget, paths: [RepoPath], contextLines: Int) async throws -> [FileDiff] {
        guard case .commit(let id) = target else { return [] }
        return await state.files[id] ?? []
    }
    func content(of path: RepoPath, at version: FileVersion) async throws -> [UInt8] { [] }
    func log(_ query: LogQuery) async throws -> [Commit] { await state.history }
    func refs() async throws -> [Ref] {
        guard let head = await state.head else { return [] }
        return [Ref(fullName: "refs/heads/main", kind: .localBranch, target: head, isHead: true)]
    }
    func remotes() async throws -> [Remote] { [] }
    func stage(_ paths: [RepoPath]) async throws {}
    func unstage(_ paths: [RepoPath]) async throws {}
    func applyToIndex(_ patch: IndexPatch) async throws {}
    func discardWorkingTreeChanges(_ paths: [RepoPath]) async throws {}
    func commit(message: String, options: CommitOptions) async throws -> ObjectID { ObjectID("0") }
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
    func isPublished(_ commit: ObjectID) async throws -> Bool {
        if let error = await state.publishedError { throw error }
        return await state.published
    }
    func squash(_ request: SquashRequest) async throws -> SquashResult { try await state.recordSquash(request) }
}

/// Линейная история e ← d ← c ← b ← a (e — HEAD ветки main).
private let linear = [
    c("e", ["d"], subject: "E"), c("d", ["c"], subject: "D"), c("c", ["b"], subject: "C"),
    c("b", ["a"], subject: "B"), c("a", subject: "A"),
]

private func lookup(_ commits: [Commit]) -> (ObjectID) -> Commit? {
    { id in commits.first { $0.id == id } }
}

private func plan(
    _ ids: [String], in commits: [Commit] = linear, branch: String? = "main", head: String? = "e",
    operation: InProgressOperation = .none
) -> Result<SquashPlan, SquashUnavailability> {
    SquashPlanner.plan(
        selected: Set(ids.map(ObjectID.init)), branch: branch, head: head.map(ObjectID.init), operation: operation,
        commit: lookup(commits))
}

@Suite struct SquashPlannerTests {
    @Test func headSegmentHasNoDescendants() throws {
        let plan = try plan(["e", "d"]).get()
        #expect(plan.squashed.map(\.id.hex) == ["d", "e"], "от старого к новому")
        #expect(plan.descendants.isEmpty)
        #expect(plan.branchRef == "refs/heads/main" && plan.head == ObjectID("e"))
    }

    @Test func middleSegmentKeepsDescendantsOldestFirst() throws {
        let plan = try plan(["b", "c"]).get()
        #expect(plan.squashed.map(\.id.hex) == ["b", "c"])
        #expect(plan.descendants.map(\.hex) == ["d", "e"])
    }

    @Test func rootCommitCanBeSquashed() throws {
        let plan = try plan(["a", "b"]).get()
        #expect(plan.squashed.map(\.id.hex) == ["a", "b"])
        #expect(plan.squashed.first?.parents.isEmpty == true)
    }

    @Test func rejectsFewerThanTwoDetachedAndBusyHead() {
        #expect(plan(["e"]) == .failure(.notEnoughCommits))
        #expect(plan(["e", "d"], branch: nil) == .failure(.detachedHead))
        #expect(plan(["e", "d"], operation: .rebase) == .failure(.operationInProgress))
        #expect(plan(["e", "d"], head: nil) == .failure(.headNotInHistory))
        #expect(plan(["e", "d"], head: "zzz") == .failure(.headNotInHistory))
    }

    @Test func rejectsGapsAndForeignCommits() {
        #expect(plan(["e", "c"]) == .failure(.notContiguous))
        #expect(plan(["d", "x"]) == .failure(.notOnFirstParentChain))
    }

    @Test func rejectsMergesInSelectionAndAboveIt() {
        // m — merge (первый родитель d, второй f); f — вне цепочки первых родителей.
        let history = [
            c("m", ["d", "f"]), c("d", ["c"]), c("c", ["b"]), c("b", ["a"]), c("f", ["a"]), c("a"),
        ]
        #expect(plan(["m", "d"], in: history, head: "m") == .failure(.containsMerge))
        #expect(plan(["c", "b"], in: history, head: "m") == .failure(.containsMerge), "merge между отрезком и HEAD")
        #expect(plan(["f", "a"], in: history, head: "m") == .failure(.notOnFirstParentChain))
        #expect(throws: Never.self) { _ = plan(["d", "c"], in: history, head: "d") }
        #expect((try? plan(["d", "c"], in: history, head: "d").get()) != nil, "merge ниже HEAD-цепочки не мешает")
    }

    @Test func defaultMessageJoinsFullMessagesOldestFirst() throws {
        let history = [
            Commit(
                id: ObjectID("b"), parents: [ObjectID("a")], author: c("x").author, committer: c("x").committer,
                subject: "Second", body: "details\n"),
            c("a", subject: "First"),
        ]
        let plan = try plan(["a", "b"], in: history, head: "b").get()
        #expect(plan.defaultMessage == "First\n\nSecond\n\ndetails")
        let request = plan.request(message: "m")
        #expect(request.squashed.map(\.hex) == ["a", "b"] && request.expectedHead == ObjectID("b") && request.message == "m")
    }
}

@Suite struct CommitFileUnionTests {
    @Test func mergesByPathKeepingOldestAndNewestCommit() {
        let result = CommitFileUnion.merge([
            (ObjectID("a"), [CommitFile(path: "x.txt", change: .added), CommitFile(path: "y.txt", change: .modified)]),
            (ObjectID("b"), [CommitFile(path: "x.txt", change: .modified)]),
            (ObjectID("c"), [CommitFile(path: "z.txt", oldPath: "y.txt", change: .renamed), CommitFile(path: "x.txt", change: .modified)]),
        ])
        #expect(result.files.map(\.path.rawValue) == ["x.txt", "y.txt", "z.txt"])
        #expect(result.files[0].change == .added, "добавлен самым старым")
        #expect(result.spans["x.txt"] == CommitFileSpan(oldest: ObjectID("a"), newest: ObjectID("c"), oldPath: nil))
        #expect(result.spans["y.txt"]?.newest == ObjectID("a"))
        #expect(result.spans["z.txt"] == CommitFileSpan(oldest: ObjectID("c"), newest: ObjectID("c"), oldPath: "y.txt"))
    }

    @Test func deletedByNewestCommitWins() {
        let result = CommitFileUnion.merge([
            (ObjectID("a"), [CommitFile(path: "x.txt", change: .modified)]),
            (ObjectID("b"), [CommitFile(path: "x.txt", change: .deleted)]),
        ])
        #expect(result.files == [CommitFile(path: "x.txt", change: .deleted)])
    }
}

@MainActor
@Suite struct GitLogMultiSelectionTests {
    private func makeModel() async -> (GitLogModel, MultiGit, Repository) {
        let git = MultiGit()
        await git.state.set(history: linear, head: "e")
        await git.state.set(files: [
            ObjectID("b"): [FileDiff(oldPath: nil, newPath: "x.txt", change: .added)],
            ObjectID("c"): [FileDiff(oldPath: "x.txt", newPath: "x.txt", change: .modified), FileDiff(oldPath: nil, newPath: "y.txt", change: .added)],
            ObjectID("d"): [FileDiff(oldPath: "x.txt", newPath: "x.txt", change: .modified)],
        ])
        let repository = Repository(root: RepositoryRoot(path: "/r"), git: git)
        await repository.refresh()
        let model = GitLogModel(repository: repository)
        await model.reload()
        return (model, git, repository)
    }

    @Test func multiSelectionOrdersByLogAndUnionsFiles() async {
        let (model, _, _) = await makeModel()
        model.select(ids: [ObjectID("b"), ObjectID("d"), ObjectID("c")], primary: ObjectID("c"))
        #expect(model.selectedIDs.map(\.hex) == ["d", "c", "b"], "новые выше")
        #expect(model.selection == ObjectID("c") && model.hasMultipleSelection)
        await model.waitForDetails()
        #expect(model.details?.files?.map(\.path.rawValue) == ["x.txt", "y.txt"])
        #expect(model.fileSpans["x.txt"] == CommitFileSpan(oldest: ObjectID("b"), newest: ObjectID("d"), oldPath: nil))
        #expect(model.diffTab(for: "x.txt") == DiffTab(.commits(oldest: ObjectID("b"), newest: ObjectID("d"), count: 3), path: "x.txt", list: .log))
        #expect(model.diffTab(for: "y.txt")?.content == .commits(oldest: ObjectID("c"), newest: ObjectID("c"), count: 3))
        #expect(model.neighborFile(of: "x.txt", in: ObjectID("d"), direction: .forward) == "y.txt")
    }

    @Test func singleSelectionBehavesAsBefore() async {
        let (model, _, _) = await makeModel()
        model.select(ObjectID("c"))
        await model.waitForDetails()
        #expect(model.selectedIDs == [ObjectID("c")] && !model.hasMultipleSelection)
        #expect(model.fileSpans.isEmpty)
        #expect(model.diffTab(for: "y.txt") == DiffTab.commit(ObjectID("c"), "y.txt"))
        model.select(nil)
        #expect(model.selectedIDs.isEmpty && model.selection == nil && model.details == nil)
    }

    @Test func reloadDropsVanishedIDsFromSelection() async {
        let (model, git, _) = await makeModel()
        model.select(ids: [ObjectID("e"), ObjectID("d"), ObjectID("c")], primary: ObjectID("d"))
        await git.state.set(history: Array(linear.dropFirst(2)), head: "c")
        await model.reload()
        #expect(model.selectedIDs == [ObjectID("c")])
        #expect(model.selection == ObjectID("c"))
        await git.state.set(history: Array(linear.dropFirst(3)), head: "b")
        await model.reload()
        #expect(model.selectedIDs.isEmpty && model.selection == nil)
    }

    @Test func squashPlanFollowsSelectionAndRepositoryState() async {
        let (model, git, repository) = await makeModel()
        model.select(ids: [ObjectID("d"), ObjectID("e")], primary: nil)
        #expect((try? model.squashPlan.get())?.squashed.map(\.id.hex) == ["d", "e"])
        model.select(ids: [ObjectID("e"), ObjectID("c")], primary: nil)
        #expect(model.squashPlan == .failure(.notContiguous))
        model.select(ObjectID("e"))
        #expect(model.squashPlan == .failure(.notEnoughCommits))
        model.select(ids: [ObjectID("d"), ObjectID("e")], primary: nil)
        await git.state.set(operation: .cherryPick)
        await repository.refresh()
        #expect(model.squashPlan == .failure(.operationInProgress))
    }

    @Test func squashSendsRequestReloadsAndSelectsNewCommit() async throws {
        let (model, git, _) = await makeModel()
        model.select(ids: [ObjectID("b"), ObjectID("c")], primary: nil)
        let plan = try model.squashPlan.get()
        let rewritten = [c("e2", ["d2"]), c("d2", ["s"]), c("s", ["a"], subject: "Squashed"), c("a")]
        await git.state.set(squashResult: SquashResult(squashCommit: ObjectID("s"), newHead: ObjectID("e2")), history: rewritten, head: "e2")

        try await model.squash(plan, message: "Squashed")
        let request = await git.state.squashRequests.first
        #expect(request == SquashRequest(
            branchRef: "refs/heads/main", expectedHead: ObjectID("e"), squashed: [ObjectID("b"), ObjectID("c")],
            descendants: [ObjectID("d"), ObjectID("e")], message: "Squashed"))
        #expect(model.commits.map(\.id.hex) == ["e2", "d2", "s", "a"])
        #expect(model.selectedIDs == [ObjectID("s")] && model.selection == ObjectID("s"))
        #expect(!model.isPerformingAction)
    }

    @Test func squashFailureThrowsAndKeepsSelection() async throws {
        let (model, git, _) = await makeModel()
        model.select(ids: [ObjectID("d"), ObjectID("e")], primary: nil)
        let plan = try model.squashPlan.get()
        await git.state.set(squashError: GitError(kind: .commandFailed, message: "stale"))
        await #expect(throws: GitError.self) { try await model.squash(plan, message: "x") }
        #expect(model.selectedIDs.map(\.hex) == ["e", "d"])
    }

    @Test func dialogUsesDefaultMessageWarnsAboutPublishedAndReportsFailure() async throws {
        let (model, git, _) = await makeModel()
        model.select(ids: [ObjectID("c"), ObjectID("d")], primary: nil)
        let dialog = SquashDialogModel(plan: try model.squashPlan.get(), log: model)
        #expect(dialog.message == "C\n\nD" && !dialog.isLoaded && !dialog.canSquash, "до load() Squash недоступен")
        await git.state.set(published: true)
        await dialog.load()
        #expect(dialog.isPublished && dialog.isLoaded && dialog.canSquash)
        dialog.message = "  \n "
        #expect(!dialog.canSquash)
        #expect(await dialog.squash() == false)
        #expect(await git.state.squashRequests.isEmpty, "пустое сообщение git не вызывает")

        dialog.message = "Combined"
        await git.state.set(squashError: GitError(kind: .commandFailed, message: "boom"))
        #expect(await dialog.squash() == false)
        #expect(dialog.failure?.details == "boom" || dialog.failure != nil)
        await git.state.set(squashError: nil)
        #expect(await dialog.squash())
        #expect(dialog.failure == nil)
    }

    @Test func publishCheckErrorIsReportedAndSquashStaysAllowed() async throws {
        let (model, git, _) = await makeModel()
        model.select(ids: [ObjectID("c"), ObjectID("d")], primary: nil)
        let dialog = SquashDialogModel(plan: try model.squashPlan.get(), log: model)
        await git.state.set(publishedError: GitError(kind: .commandFailed, message: "boom"))
        await dialog.load()
        #expect(dialog.publishCheckFailed && !dialog.isPublished && dialog.isLoaded && dialog.canSquash)
        await #expect(throws: GitError.self) { try await model.isPublished(dialog.plan) }
        #expect(await dialog.squash())
    }
}

@Suite struct CommitDiffTabTests {
    @Test func spanTabShowsCommitCountAndSpanSource() {
        let tab = DiffTab(
            .commits(oldest: ObjectID("old"), newest: ObjectID("new"), count: 3), path: "src/a.swift",
            oldPath: "src/b.swift", list: .log)
        #expect(tab.source(in: nil) == .commitSpan(oldest: ObjectID("old"), newest: ObjectID("new"), "src/a.swift", oldPath: "src/b.swift"))
        #expect(tab.title == "a.swift @ 3 commits")
        #expect(DiffTab.commit(ObjectID("abcdef123456"), "a.txt").source(in: nil) == .commit(ObjectID("abcdef123456"), "a.txt"))
        #expect(DiffTab.commit(ObjectID("abcdef123456"), "a.txt").title == "a.txt @ abcdef12")
    }
}
