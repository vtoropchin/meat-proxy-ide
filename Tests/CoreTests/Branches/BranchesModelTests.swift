import Testing
@testable import Core

/// Состояние фейкового git: ссылки, status, журнал вызовов, ошибка следующей операции.
private actor BranchGitState {
    var refs: [Ref] = []
    var branch = BranchStatus(head: ObjectID("aaa"), name: "main")
    var remotes: [Remote] = [Remote(name: "origin", fetchURL: "/r", pushURL: "/r")]
    var calls: [String] = []
    var failures: [String: GitError] = [:]
    var fetchMovesBehind: Int?

    func set(refs: [Ref]) { self.refs = refs }
    func set(branch: BranchStatus) { self.branch = branch }
    func set(remotes: [Remote]) { self.remotes = remotes }
    func fail(_ call: String, with error: GitError) { failures[call] = error }
    func setFetchMovesBehind(_ value: Int?) { fetchMovesBehind = value }

    func record(_ call: String) throws {
        calls.append(call)
        let key = String(call.prefix { $0 != " " })
        if let error = failures.removeValue(forKey: key) { throw error }
        if key == "fetch", let behind = fetchMovesBehind { branch.behind = behind }
    }
}

private struct BranchGit: GitClient {
    let state: BranchGitState

    func status() async throws -> WorkingTreeStatus { WorkingTreeStatus(branch: await state.branch, entries: []) }
    func inProgressOperation() async throws -> InProgressOperation { .none }
    func diff(_ target: DiffTarget, paths: [RepoPath], contextLines: Int) async throws -> [FileDiff] { [] }
    func content(of path: RepoPath, at version: FileVersion) async throws -> [UInt8] { [] }
    func log(_ query: LogQuery) async throws -> [Commit] { [] }
    func refs() async throws -> [Ref] { await state.refs }
    func remotes() async throws -> [Remote] { await state.remotes }
    func stage(_ paths: [RepoPath]) async throws {}
    func unstage(_ paths: [RepoPath]) async throws {}
    func applyToIndex(_ patch: IndexPatch) async throws {}
    func discardWorkingTreeChanges(_ paths: [RepoPath]) async throws {}
    func commit(message: String, options: CommitOptions) async throws -> ObjectID { ObjectID("0") }
    func fetch(_ options: FetchOptions) async throws { try await state.record("fetch \(options.remote ?? "--all")") }
    func pull(_ options: PullOptions) async throws { try await state.record("pull \(options.mode)") }
    func push(_ options: PushOptions) async throws {
        try await state.record(
            "push \(options.remote ?? "-") \(options.refspec ?? "-") \(options.setUpstream ? "-u" : "")")
    }
    func checkout(_ target: CheckoutTarget) async throws {
        switch target {
        case .branch(let name): try await state.record("checkout \(name)")
        case .newBranch(let name, let start): try await state.record("checkout -b \(name) \(start ?? "HEAD")")
        case .detached(let rev): try await state.record("checkout --detach \(rev)")
        }
    }
    func createBranch(_ name: String, startPoint: String?) async throws {
        try await state.record("branch \(name) \(startPoint ?? "HEAD")")
    }
    func deleteBranch(_ name: String, force: Bool) async throws {
        try await state.record("delete \(name)\(force ? " force" : "")")
    }
    func renameBranch(_ name: String, to newName: String) async throws { try await state.record("rename \(name) \(newName)") }
    func merge(_ revision: String, options: MergeOptions) async throws { try await state.record("merge \(revision)") }
    func rebase(onto revision: String) async throws { try await state.record("rebase \(revision)") }
    func control(_ operation: InProgressOperation, _ action: OperationControl) async throws {}
    func cherryPick(_ commit: ObjectID, mainline: Int?) async throws {}
    func revert(_ commit: ObjectID, mainline: Int?) async throws {}
}

private func ref(_ name: String, head: Bool = false, upstream: String? = nil, ahead: Int? = nil, behind: Int? = nil) -> Ref {
    let kind: Ref.Kind = name.hasPrefix("refs/heads/") ? .localBranch : name.hasPrefix("refs/remotes/") ? .remoteBranch : .tag
    return Ref(fullName: name, kind: kind, target: ObjectID("aaa"), upstream: upstream, ahead: ahead, behind: behind, isHead: head)
}

@MainActor
@Suite struct BranchesModelTests {
    fileprivate let state = BranchGitState()

    private func makeModel() async -> BranchesModel {
        await state.set(refs: [
            ref("refs/heads/main", head: true, upstream: "refs/remotes/origin/main", ahead: 0, behind: 0),
            ref("refs/heads/feature"),
            ref("refs/remotes/origin/main"),
            ref("refs/remotes/origin/HEAD"),
            ref("refs/remotes/origin/topic"),
            ref("refs/tags/v1"),
        ])
        let repository = Repository(root: RepositoryRoot(path: "/repo"), git: BranchGit(state: state))
        await repository.refresh()
        return BranchesModel(repository: repository)
    }

    @Test func listsLocalAndRemoteBranchesWithFilter() async {
        let model = await makeModel()
        #expect(model.list.local.map(\.name) == ["main", "feature"])
        #expect(model.list.remote.map(\.name) == ["origin/main", "origin/topic"])
        model.filter = " TOP "
        #expect(model.list.local.isEmpty && model.list.remote.map(\.localName) == ["topic"])
    }

    @Test func folderExpansionLivesInModelAndShapesSections() async {
        let model = await makeModel()
        #expect(model.sections.map(\.title) == ["Local", "Remote"])
        #expect(model.sections[1].rows.map(\.title) == ["origin"])
        model.setFolder("folder:remote:origin", expanded: true)
        #expect(model.sections[1].rows.map(\.title) == ["origin", "main", "topic"])
        model.filter = "top"
        #expect(model.sections.map(\.title) == ["Remote"])
        model.filter = ""
        #expect(model.sections[1].rows.count == 3)
    }

    @Test func checkoutOfRemoteBranchCreatesOrReusesLocalBranch() async throws {
        let model = await makeModel()
        let topic = try #require(model.list.remote.first { $0.name == "origin/topic" })
        await model.checkout(topic)
        let main = try #require(model.list.remote.first { $0.name == "origin/main" })
        await model.checkout(main)
        let feature = try #require(model.list.localBranch(named: "feature"))
        await model.checkout(feature)
        #expect(await state.calls == ["checkout -b topic origin/topic", "checkout main", "checkout feature"])
        #expect(model.notice == "Checked out feature" && model.failure == nil && !model.isBusy)
    }

    @Test func createRenameMergeRebaseCallGit() async throws {
        let model = await makeModel()
        let feature = try #require(model.list.localBranch(named: "feature"))
        await model.createBranch("new/one")
        await model.createBranch("two", from: feature, checkout: false)
        await model.rename(feature, to: "feature-2")
        await model.mergeIntoCurrent(feature)
        await model.rebaseCurrent(onto: feature)
        #expect(await state.calls == [
            "checkout -b new/one HEAD", "branch two feature", "rename feature feature-2", "merge feature", "rebase feature",
        ])
    }

    @Test func invalidOrTakenNamesAreRejectedBeforeGit() async throws {
        let model = await makeModel()
        #expect(model.problem(withNewName: "feature") == "Branch 'feature' already exists")
        #expect(model.problem(withNewName: "bad name") != nil)
        await model.createBranch("a..b")
        #expect(model.failure?.title == "Cannot create branch")
        let feature = try #require(model.list.localBranch(named: "feature"))
        await model.rename(feature, to: "main")
        #expect(model.failure?.explanation == "Branch 'main' already exists")
        #expect(await state.calls.isEmpty)
    }

    @Test func deleteOfUnmergedBranchAsksForForce() async throws {
        let model = await makeModel()
        let feature = try #require(model.list.localBranch(named: "feature"))
        await state.fail("delete", with: GitError(kind: .branchNotFullyMerged, message: "error: not fully merged"))
        await model.delete(feature)
        #expect(model.unmergedBranch == feature && model.failure == nil)
        await model.delete(feature, force: true)
        #expect(model.unmergedBranch == nil)
        #expect(await state.calls == ["delete feature", "delete feature force"])

        let current = try #require(model.list.localBranch(named: "main"))
        await model.delete(current)
        #expect(model.failure?.title == "Cannot delete branch")
    }

    @Test func deleteOfRemoteBranchPushesDeletion() async throws {
        let model = await makeModel()
        let topic = try #require(model.list.remote.first { $0.name == "origin/topic" })
        await model.delete(topic)
        #expect(await state.calls == ["push origin :refs/heads/topic ", "fetch origin"])
    }

    @Test func updateProjectFetchesAndMergesOnlyWhenBehind() async {
        let model = await makeModel()
        await model.updateProject()
        #expect(model.notice == "Fetched all remotes; the current branch has no upstream")
        await state.set(branch: BranchStatus(head: ObjectID("aaa"), name: "main", upstream: "origin/main", ahead: 0, behind: 0))
        await state.setFetchMovesBehind(2)
        await model.updateProject()
        #expect(await state.calls == ["fetch --all", "fetch --all", "pull merge"])
        #expect(model.notice == "Updated main from origin/main: 2 commits")
    }

    @Test func pushUsesUpstreamOrSetsItOnOrigin() async {
        let model = await makeModel()
        await model.push()
        #expect(model.notice == "Pushed main to origin/main")
        await state.set(branch: BranchStatus(head: ObjectID("aaa"), name: "main", upstream: "origin/main", ahead: 3, behind: 0))
        await model.repository.refresh()
        await model.push()
        #expect(model.notice == "Pushed 3 commits to origin/main")
        #expect(await state.calls == ["push origin main -u", "push - - "])
    }

    @Test func pushWithoutRemoteOrBranchExplainsWhy() async {
        let model = await makeModel()
        await state.set(remotes: [])
        await model.push()
        #expect(model.failure?.explanation.contains("no remotes") == true)
        await state.set(branch: BranchStatus(head: ObjectID("aaa")))
        await model.repository.refresh()
        await model.push()
        #expect(model.failure?.explanation.contains("detached") == true)
        #expect(await state.calls.isEmpty)
    }

    @Test func gitErrorsBecomeReadableFailures() async {
        let model = await makeModel()
        await state.fail("push", with: GitError(
            kind: .pushRejected, arguments: ["push"], exitCode: 1, message: "! [rejected] main -> main (fetch first)"))
        await state.set(branch: BranchStatus(head: ObjectID("aaa"), name: "main", upstream: "origin/main", ahead: 1, behind: 1))
        await model.repository.refresh()
        await model.push()
        let failure = model.failure
        #expect(failure?.title == "Push failed")
        #expect(failure?.explanation.contains("Update the project") == true)
        #expect(failure?.details.contains("[rejected]") == true)
        #expect(model.notice == nil && !model.isBusy)
        model.dismissFailure()
        #expect(model.failure == nil)
    }
}

@MainActor
@Suite struct BranchesModelReviewTests {
    fileprivate let state = BranchGitState()

    private func makeModel() async -> BranchesModel {
        await state.set(refs: [
            ref("refs/heads/main", head: true),
            ref("refs/remotes/origin/main"),
            ref("refs/remotes/team/fork/feature"),
        ])
        await state.set(remotes: [
            Remote(name: "origin", fetchURL: "/r", pushURL: "/r"), Remote(name: "team/fork", fetchURL: "/f", pushURL: "/f"),
        ])
        let repository = Repository(root: RepositoryRoot(path: "/repo"), git: BranchGit(state: state))
        await repository.refresh()
        return BranchesModel(repository: repository)
    }

    @Test func branchFromRemoteStartsAtCommitWithoutTracking() async throws {
        let model = await makeModel()
        let remoteMain = try #require(model.list.remote.first { $0.name == "origin/main" })
        await model.createBranch("feature", from: remoteMain)
        #expect(await state.calls == ["checkout -b feature aaa"])
    }

    @Test func remoteWithSlashResolvesByKnownRemoteNames() async throws {
        let model = await makeModel()
        let entry = try #require(model.list.remote.first { $0.name == "team/fork/feature" })
        await model.checkout(entry)
        await model.delete(entry)
        #expect(await state.calls == [
            "checkout -b feature team/fork/feature", "push team/fork :refs/heads/feature ", "fetch team/fork",
        ])
    }

    @Test func pushWithRenamedUpstreamPushesSameNameAndResetsUpstream() async {
        let model = await makeModel()
        await state.set(branch: BranchStatus(head: ObjectID("aaa"), name: "bar", upstream: "origin/foo", ahead: 0, behind: 0))
        await model.repository.refresh()
        await model.push()
        #expect(await state.calls == ["push origin bar -u"])
        #expect(model.notice == "Pushed bar to origin/bar")
    }

    @Test func updateWithGoneUpstreamSaysSo() async {
        let model = await makeModel()
        await state.set(branch: BranchStatus(head: ObjectID("aaa"), name: "main", upstream: "origin/gone"))
        await model.repository.refresh()
        await model.updateProject()
        #expect(model.notice == "Fetched all remotes; upstream origin/gone of main is gone")
        #expect(await state.calls == ["fetch --all"])
    }

    @Test func remoteCheckoutOfExistingLocalDoesNotClaimTracking() async throws {
        let model = await makeModel()
        let remoteMain = try #require(model.list.remote.first { $0.name == "origin/main" })
        await model.checkout(remoteMain)
        #expect(model.notice == "Checked out main")
    }
}

@Suite struct BranchNameTests {
    @Test(arguments: ["feature", "fix/JIRA-1", "user/a.b", "v1.2"])
    func validNames(_ name: String) { #expect(BranchName.problem(with: name) == nil) }

    @Test(arguments: ["", " ", "a b", "a..b", "-x", "x/", "/x", "a//b", "x.lock", "x.", "a~b", "a^b", "a:b", "a?b", "a*b", "a[b", "a\\b", "@", "a@{b", "a/.b"])
    func invalidNames(_ name: String) { #expect(BranchName.problem(with: name) != nil) }

    @Test func existingNameIsTaken() {
        #expect(BranchName.problem(with: "main", existing: ["main"]) == "Branch 'main' already exists")
        #expect(BranchName.problem(with: "Main", existing: ["main"]) == "Branch 'main' already exists")
        #expect(BranchName.problem(with: "feature/x", existing: ["feature"]) == "Conflicts with existing branch 'feature'")
        #expect(BranchName.problem(with: "feature", existing: ["feature/x"]) == "Conflicts with existing branch 'feature/x'")
        #expect(BranchName.problem(with: "HEAD") != nil)
        #expect(BranchName.problem(with: "feature-2", existing: ["feature"]) == nil)
    }
}

@Suite struct BranchListTests {
    @Test func currentBranchFirstAndSyncText() {
        let list = BranchList(refs: [
            ref("refs/heads/b", upstream: "refs/remotes/origin/b", ahead: 2, behind: 1),
            ref("refs/heads/A"),
            ref("refs/heads/z", head: true, upstream: "refs/remotes/origin/z", ahead: 0, behind: 0),
        ])
        #expect(list.local.map(\.name) == ["z", "A", "b"])
        #expect(list.local.map(\.syncText) == [nil, nil, "↑2 ↓1"])
    }

    @Test func remoteNamesSplitIntoRemoteAndLocalName() throws {
        let list = BranchList(refs: [ref("refs/remotes/upstream/feature/x")])
        let entry = try #require(list.remote.first)
        #expect(entry.kind == .remote("upstream") && entry.localName == "feature/x")
    }
}

@Suite struct GitFailureMessageTests {
    @Test func everyKindHasExplanationAndTitleNamesOperation() {
        let message = GitFailureMessage(
            operation: "Checkout", error: GitError(kind: .localChangesWouldBeOverwritten, arguments: ["switch"], message: "x"))
        #expect(message.title == "Checkout failed" && message.details == "x")
        #expect(message.explanation.contains("local changes"))
        let auth = GitFailureMessage(operation: "Fetch", error: GitError(kind: .authenticationFailed, arguments: ["fetch"]))
        #expect(auth.explanation.contains("credentials"))
    }
}
