import Testing
@testable import Core

/// Фейковый git окна Push: ссылки, коммиты по ревизиям и журнал вызовов задаёт тест.
private actor PushGitState {
    var branch = BranchStatus(head: ObjectID("h1"), name: "main", upstream: "origin/main", ahead: 2, behind: 0)
    var refs: [Ref] = []
    var remotes = [Remote(name: "origin", fetchURL: "/r", pushURL: "/r")]
    /// Ответы `log` по тексту ревизий через пробел.
    var logs: [String: [Commit]] = [:]
    var queries: [LogQuery] = []
    var diffs: [DiffTarget] = []
    var diffResult: [FileDiff] = []
    var pushes: [PushOptions] = []
    var pushError: GitError?

    func set(branch: BranchStatus) { self.branch = branch }
    func set(refs: [Ref]) { self.refs = refs }
    func set(remotes: [Remote]) { self.remotes = remotes }
    func set(log: [Commit], for revisions: String) { logs[revisions] = log }
    func set(diffResult: [FileDiff]) { self.diffResult = diffResult }
    func set(pushError: GitError?) { self.pushError = pushError }

    func log(_ query: LogQuery) -> [Commit] {
        queries.append(query)
        guard case .revisions(let revisions) = query.revisions else { return [] }
        return logs[revisions.joined(separator: " ")] ?? []
    }

    func diff(_ target: DiffTarget) -> [FileDiff] {
        diffs.append(target)
        return diffResult
    }

    func push(_ options: PushOptions) throws {
        if let pushError { throw pushError }
        pushes.append(options)
    }
}

private struct PushGit: GitClient {
    let state: PushGitState

    func status() async throws -> WorkingTreeStatus { WorkingTreeStatus(branch: await state.branch, entries: []) }
    func inProgressOperation() async throws -> InProgressOperation { .none }
    func diff(_ target: DiffTarget, paths: [RepoPath], contextLines: Int) async throws -> [FileDiff] { await state.diff(target) }
    func content(of path: RepoPath, at version: FileVersion) async throws -> [UInt8] { [] }
    func log(_ query: LogQuery) async throws -> [Commit] { await state.log(query) }
    func refs() async throws -> [Ref] { await state.refs }
    func remotes() async throws -> [Remote] { await state.remotes }
    func stage(_ paths: [RepoPath]) async throws {}
    func unstage(_ paths: [RepoPath]) async throws {}
    func applyToIndex(_ patch: IndexPatch) async throws {}
    func discardWorkingTreeChanges(_ paths: [RepoPath]) async throws {}
    func commit(message: String, options: CommitOptions) async throws -> ObjectID { ObjectID("0") }
    func commit(_ changes: CommitChangeSet, message: String, options: CommitOptions) async throws -> ObjectID { ObjectID("0") }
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

private func commit(_ id: String, parent: String? = nil, subject: String = "s") -> Commit {
    let who = Signature(name: "Ann", email: "ann@x", timestamp: 0)
    return Commit(id: ObjectID(id), parents: parent.map { [ObjectID($0)] } ?? [], author: who, committer: who, subject: subject)
}

private func remoteRef(_ name: String, at id: String = "r1") -> Ref {
    Ref(fullName: "refs/remotes/\(name)", kind: .remoteBranch, target: ObjectID(id))
}

@MainActor
@Suite struct PushDialogModelTests {
    fileprivate let state = PushGitState()

    private func makeModel(
        settings: PushSettingsModel = PushSettingsModel(), onPushed: @escaping @MainActor (String) -> Void = { _ in }
    ) async -> PushDialogModel {
        await state.set(refs: [remoteRef("origin/main"), remoteRef("origin/other", at: "r2")])
        await state.set(log: [commit("c2", parent: "c1", subject: "second"), commit("c1", parent: "r1", subject: "first")], for: "origin/main..HEAD")
        let repository = Repository(root: RepositoryRoot(path: "/repo"), git: PushGit(state: state))
        await repository.refresh()
        return PushDialogModel(
            repository: repository, projectName: "proj", settings: settings, fileListMode: CommitFileListViewModeModel(),
            onPushed: onPushed, sleep: { _ in })
    }

    // MARK: Какие коммиты и куда (C2)

    @Test func upstreamWithSameTargetListsUpstreamRange() async {
        let model = await makeModel()
        await model.load()
        #expect(model.branchName == "main" && model.remote == "origin" && model.targetBranch == "main")
        #expect(model.commits.map(\.id.hex) == ["c2", "c1"])
        #expect(model.targetExists && model.hasUpstream && !model.nothingToPush && model.canPush)
        let queries = await state.queries
        #expect(queries.first?.revisions == .revisions(["origin/main..HEAD"]))
        #expect(queries.first?.maxCount == PushCommitRange.limit + 1)
    }

    @Test func withoutUpstreamExcludesAllRemoteRefs() async {
        let model = await makeModel()
        await state.set(branch: BranchStatus(head: ObjectID("h1"), name: "feature"))
        await state.set(log: [commit("f1", parent: "r1")], for: "HEAD ^refs/remotes/origin/main ^refs/remotes/origin/other")
        await model.repository.refresh()
        await model.load()
        #expect(model.remote == "origin" && model.targetBranch == "feature")
        #expect(model.commits.map(\.id.hex) == ["f1"])
        #expect(!model.targetExists && !model.hasUpstream, "новая ветка: метка New и --set-upstream")
        #expect(model.canPush)
    }

    @Test func nothingToPushDisablesPush() async {
        let model = await makeModel()
        await state.set(log: [], for: "origin/main..HEAD")
        await model.load()
        #expect(model.nothingToPush && model.commits.isEmpty)
        #expect(!model.canPush && !model.canForcePush)
        await model.push()
        #expect(await state.pushes.isEmpty)
    }

    @Test func behindRemoteShowsWarning() async {
        let model = await makeModel()
        await state.set(log: [commit("x1"), commit("x2"), commit("x3")], for: "HEAD..refs/remotes/origin/main")
        await model.load()
        #expect(model.behindCount == 3)
        #expect(model.behindWarning == "3 commits on the remote are not in the local branch")
        #expect(model.canPush, "предупреждение не запрещает push: git сам откажет")
    }

    @Test func goneUpstreamFallsBackToRemoteRefs() async {
        let model = await makeModel()
        await state.set(refs: [remoteRef("origin/other", at: "r2")])
        await state.set(log: [commit("c1")], for: "HEAD ^refs/remotes/origin/other")
        await model.repository.refresh()
        await model.load()
        #expect(model.commits.map(\.id.hex) == ["c1"] && !model.targetExists)
    }

    @Test func detachedHeadAndNoRemotesGiveNoWindowState() async {
        let model = await makeModel()
        await state.set(remotes: [])
        await model.load()
        #expect(model.loadFailure?.explanation.contains("no remotes") == true && !model.canPush)
        await state.set(branch: BranchStatus(head: ObjectID("h1")))
        await model.repository.refresh()
        await model.load()
        #expect(model.loadFailure?.explanation.contains("detached") == true)
    }

    @Test func exactlyTheLimitIsNotTruncated() async {
        let model = await makeModel()
        await state.set(log: (0..<PushCommitRange.limit).map { commit("c\($0)") }, for: "origin/main..HEAD")
        await model.load()
        #expect(model.commits.count == PushCommitRange.limit && !model.isTruncated)
    }

    @Test func protectedTargetCannotBeReachedThroughFullRefName() async {
        let model = await makeModel()
        await model.load()
        await state.set(log: [commit("n1")], for: "HEAD ^refs/remotes/origin/main ^refs/remotes/origin/other")
        model.targetBranch = "refs/heads/main"
        await model.waitUntilLoaded()
        await model.push()
        // Ссылка собирается из полных имён: «refs/heads/main» — другая ветка refs/heads/refs/heads/main, не main.
        #expect(await state.pushes.map(\.refspec) == ["refs/heads/main:refs/heads/refs/heads/main"])
    }

    @Test func truncatesAtTheLimit() async {
        let model = await makeModel()
        let many = (0...PushCommitRange.limit).map { commit("c\($0)") }
        await state.set(log: many, for: "origin/main..HEAD")
        await model.load()
        #expect(model.commits.count == PushCommitRange.limit && model.isTruncated)
    }

    // MARK: Remote и ветка назначения

    @Test func remoteChoiceResetsTargetAndReloads() async {
        let model = await makeModel()
        await state.set(remotes: [
            Remote(name: "origin", fetchURL: "/r", pushURL: "/r"), Remote(name: "fork", fetchURL: "/f", pushURL: "/f"),
        ])
        await state.set(refs: [remoteRef("origin/main"), remoteRef("fork/main", at: "f1")])
        await state.set(log: [commit("c9")], for: "HEAD ^refs/remotes/fork/main")
        await model.repository.refresh()
        await model.load()
        model.selectRemote("fork")
        await model.waitUntilLoaded()
        #expect(model.remote == "fork" && model.targetBranch == "main", "upstream на другом remote: имя локальной ветки")
        #expect(model.commits.map(\.id.hex) == ["c9"] && model.targetExists)
        model.selectRemote("nope")
        #expect(model.remote == "fork")
    }

    @Test func editingTargetReloadsCommitsAndValidatesName() async {
        let model = await makeModel()
        await state.set(log: [commit("n1")], for: "HEAD ^refs/remotes/origin/main ^refs/remotes/origin/other")
        await model.load()
        model.targetBranch = "topic/new"
        #expect(model.isLoading)
        await model.waitUntilLoaded()
        #expect(model.commits.map(\.id.hex) == ["n1"] && !model.targetExists && model.canPush)
        model.targetBranch = "bad name"
        await model.waitUntilLoaded()
        #expect(model.targetProblem != nil && !model.canPush)
    }

    // MARK: Push (C4, C5)

    @Test func pushSendsBranchToTargetAndClosesWithNotice() async {
        var notice: String?
        let model = await makeModel { notice = $0 }
        await model.load()
        await model.push()
        #expect(await state.pushes == [PushOptions(remote: "origin", refspec: "refs/heads/main:refs/heads/main")])
        #expect(notice == "Pushed 2 commits to origin/main" && model.isFinished && model.failure == nil)
    }

    @Test func pushOfNewBranchSetsUpstreamToTheRenamedTarget() async {
        var notice: String?
        let model = await makeModel { notice = $0 }
        await state.set(branch: BranchStatus(head: ObjectID("h1"), name: "feature"))
        await state.set(log: [commit("f1")], for: "HEAD ^refs/remotes/origin/main ^refs/remotes/origin/other")
        await model.repository.refresh()
        await model.load()
        model.targetBranch = "release"
        await model.waitUntilLoaded()
        await state.set(log: [commit("f1")], for: "HEAD ^refs/remotes/origin/main ^refs/remotes/origin/other")
        await model.push()
        #expect(await state.pushes == [PushOptions(remote: "origin", refspec: "refs/heads/feature:refs/heads/release", setUpstream: true)])
        #expect(notice == "Pushed 1 commit to origin/release")
    }

    @Test func rejectionStaysInTheWindow() async {
        var notice: String?
        let model = await makeModel { notice = $0 }
        await state.set(pushError: GitError(kind: .pushRejected, arguments: ["push"], exitCode: 1, message: "! [rejected] main -> main (fetch first)"))
        await model.load()
        await model.push()
        #expect(model.failure?.kind == .pushRejected && model.failure?.details.contains("[rejected]") == true)
        #expect(notice == nil && !model.isFinished && !model.isPushing)
        #expect(model.canPush, "после отказа можно повторить")
        model.dismissFailure()
        #expect(model.failure == nil)
    }

    @Test func forcePushUsesLeaseAndIsBlockedForProtectedBranches() async {
        let settings = PushSettingsModel()
        let model = await makeModel(settings: settings)
        await state.set(branch: BranchStatus(head: ObjectID("h1"), name: "feature", upstream: "origin/feature"))
        await state.set(refs: [remoteRef("origin/feature")])
        await state.set(log: [commit("f1")], for: "origin/feature..HEAD")
        await model.repository.refresh()
        await model.load()
        #expect(model.canForcePush && model.forcePushBlockedReason == nil)
        await model.push(force: true)
        #expect(await state.pushes == [PushOptions(remote: "origin", refspec: "refs/heads/feature:refs/heads/feature", forceWithLease: true)])

        await state.set(branch: BranchStatus(head: ObjectID("h1"), name: "main", upstream: "origin/main", ahead: 2, behind: 0))
        let protected = await makeModel(settings: settings)
        await protected.load()
        #expect(protected.isTargetProtected && !protected.canForcePush && protected.canPush)
        #expect(protected.forcePushBlockedReason == "Force push to main is prohibited")
        await protected.push(force: true)
        #expect(await state.pushes.count == 1, "Force Push в main не уходит")
    }

    @Test func protectedListFollowsSettings() async {
        let settings = PushSettingsModel()
        settings.protectedBranchesText = "release/*"
        let model = await makeModel(settings: settings)
        await model.load()
        #expect(!model.isTargetProtected && model.canForcePush)
        model.targetBranch = "release/1.0"
        #expect(model.isTargetProtected)
    }

    @Test func tagsChoiceMapsToPushOptions() async {
        let settings = PushSettingsModel()
        let model = await makeModel(settings: settings)
        await model.load()
        #expect(!settings.tags.isEnabled, "по умолчанию выключено")
        settings.tags = PushTagsChoice(isEnabled: true, mode: .all)
        await model.push()
        settings.tags = PushTagsChoice(isEnabled: true, mode: .currentBranch)
        let second = await makeModel(settings: settings)
        await second.load()
        await second.push()
        settings.tags = PushTagsChoice(isEnabled: false, mode: .currentBranch)
        let third = await makeModel(settings: settings)
        await third.load()
        await third.push()
        #expect(await state.pushes == [
            PushOptions(remote: "origin", refspec: "refs/heads/main:refs/heads/main", tags: true),
            PushOptions(remote: "origin", refspec: "refs/heads/main:refs/heads/main", followTags: true),
            PushOptions(remote: "origin", refspec: "refs/heads/main:refs/heads/main"),
        ])
    }

    // MARK: Файлы и дифф (C3)

    @Test func selectingBranchRowShowsWholeRangeAndCommitShowsItsFiles() async {
        let model = await makeModel()
        await state.set(diffResult: [
            FileDiff(oldPath: "a.txt", newPath: "a.txt", change: .modified), FileDiff(oldPath: nil, newPath: "d/b.txt", change: .added),
        ])
        await model.load()
        await model.waitUntilLoaded()
        // Ветка назначения есть на remote: диапазон — от неё до HEAD.
        #expect(await state.diffs.last == .range(base: ObjectID("r1"), head: ObjectID("c2")))
        #expect(model.files.files?.map(\.path) == ["a.txt", "d/b.txt"])
        #expect(model.diffTab(for: "a.txt")?.source(in: nil) == .range(base: ObjectID("r1"), head: ObjectID("c2"), "a.txt", oldPath: nil))

        model.select(.commit(ObjectID("c1")))
        await model.waitUntilLoaded()
        #expect(await state.diffs.last == .commit(ObjectID("c1")))
        #expect(model.selectedCommit?.subject == "first")
        #expect(model.diffTab(for: "a.txt")?.source(in: nil) == .commit(ObjectID("c1"), "a.txt"))

        model.select(.branch)
        #expect(model.selectedCommit == nil)
    }

    @Test func newBranchRangeStartsAtTheParentOfTheOldestCommit() async {
        let model = await makeModel()
        await state.set(branch: BranchStatus(head: ObjectID("h1"), name: "feature"))
        await state.set(log: [commit("f2", parent: "f1"), commit("f1", parent: "base")], for: "HEAD ^refs/remotes/origin/main ^refs/remotes/origin/other")
        await model.repository.refresh()
        await model.load()
        await model.waitUntilLoaded()
        #expect(await state.diffs.last == .range(base: ObjectID("base"), head: ObjectID("f2")))
    }

    @Test func reloadKeepsSelectionWhileTheCommitIsStillOutgoing() async {
        let model = await makeModel()
        await model.load()
        model.select(.commit(ObjectID("c1")))
        await model.reload()
        #expect(model.selection == .commit(ObjectID("c1")))
        await state.set(log: [commit("c2", parent: "c1")], for: "origin/main..HEAD")
        await model.reload()
        #expect(model.selection == .branch)
    }

    @Test func reloadWithoutChangesKeepsTheFileListWithoutReloadingIt() async {
        let model = await makeModel()
        await state.set(diffResult: [FileDiff(oldPath: "a.txt", newPath: "a.txt", change: .modified)])
        await model.load()
        await model.waitUntilLoaded()
        model.files.selectFile("a.txt")
        let diffCount = await state.diffs.count
        // Возврат в окно (например, после закрытия окна диффа): коммиты те же — дерево не перечитывается.
        await model.reload()
        #expect(model.files.files?.map(\.path) == ["a.txt"])
        #expect(model.files.selectedFile == "a.txt")
        #expect(!model.isLoading)
        #expect(await state.diffs.count == diffCount)
        // Новый исходящий коммит — файлы перечитываются.
        await state.set(log: [commit("c3", parent: "c2"), commit("c2", parent: "c1"), commit("c1", parent: "r1")], for: "origin/main..HEAD")
        await model.reload()
        await model.waitUntilLoaded()
        #expect(await state.diffs.count == diffCount + 1)
    }
}

@MainActor
@Suite struct PushSettingsTests {
    @Test func protectedPatternsParseAndMatch() {
        #expect(ProtectedBranches.patterns(from: "main, master;release/*\n dev") == ["main", "master", "release/*", "dev"])
        let patterns = ProtectedBranches.patterns(from: ProtectedBranches.defaultText + ", release/*, *-lts, a*b*c")
        #expect(ProtectedBranches.isProtected("main", patterns: patterns))
        #expect(!ProtectedBranches.isProtected("mainline", patterns: patterns))
        #expect(!ProtectedBranches.isProtected("Main", patterns: patterns), "регистр различается")
        #expect(ProtectedBranches.isProtected("release/1.2", patterns: patterns))
        #expect(!ProtectedBranches.isProtected("release", patterns: patterns))
        #expect(ProtectedBranches.isProtected("2.x-lts", patterns: patterns))
        #expect(ProtectedBranches.isProtected("a1b2c", patterns: patterns))
        #expect(!ProtectedBranches.isProtected("ac", patterns: patterns))
        #expect(ProtectedBranches.isProtected("rel/x/y", patterns: ["rel/**"]), "двойная звёздочка")
        #expect(!ProtectedBranches.isProtected("anything", patterns: []))
    }

    private final class Store: PushSettingsStoring {
        var protected: String?
        var tags: PushTagsChoice?
        func loadProtectedBranches() -> String? { protected }
        func saveProtectedBranches(_ text: String) { protected = text }
        func loadTagsChoice() -> PushTagsChoice? { tags }
        func saveTagsChoice(_ choice: PushTagsChoice) { tags = choice }
    }

    @Test func settingsDefaultToMainAndMasterAndPersistChanges() {
        let store = Store()
        let model = PushSettingsModel(store: store)
        #expect(model.protectedBranchesText == "main, master" && model.protectedPatterns == ["main", "master"])
        #expect(model.tags == PushTagsChoice(isEnabled: false, mode: .all))
        #expect(store.protected == nil && store.tags == nil, "значения по умолчанию не записываются")
        model.protectedBranchesText = "prod"
        model.tags = PushTagsChoice(isEnabled: true, mode: .currentBranch)
        #expect(store.protected == "prod" && store.tags == PushTagsChoice(isEnabled: true, mode: .currentBranch))
        let reloaded = PushSettingsModel(store: store)
        #expect(reloaded.isProtected("prod") && !reloaded.isProtected("main") && reloaded.tags.mode == .currentBranch)
        reloaded.resetProtectedBranches()
        #expect(store.protected == "main, master")
    }
}

@Suite struct PushCommitRangeTests {
    @Test func defaultRemoteAndTarget() {
        let origin = Remote(name: "origin", fetchURL: "", pushURL: "")
        let fork = Remote(name: "team/fork", fetchURL: "", pushURL: "")
        #expect(PushCommitRange.defaultRemote(upstream: "team/fork/x", remotes: [origin, fork]) == "team/fork")
        #expect(PushCommitRange.defaultRemote(upstream: nil, remotes: [fork, origin]) == "origin")
        #expect(PushCommitRange.defaultRemote(upstream: nil, remotes: [fork]) == "team/fork")
        #expect(PushCommitRange.defaultRemote(upstream: nil, remotes: []) == nil)
        #expect(PushCommitRange.defaultTarget(branch: "bar", upstream: "origin/foo", remote: "origin") == "foo")
        #expect(PushCommitRange.defaultTarget(branch: "bar", upstream: "origin/foo", remote: "fork") == "bar")
        #expect(PushCommitRange.defaultTarget(branch: "bar", upstream: nil, remote: "origin") == "bar")
    }
}
