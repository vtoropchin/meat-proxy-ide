import Testing
@testable import Core

private let headSHA = String(repeating: "a", count: 40)
private let baseSHA = String(repeating: "b", count: 40)
private let upstreamSHA = String(repeating: "c", count: 40)

/// Фейковый git: ветка, ссылки, remote; дифф диапазона доступен только после fetch
/// (как коммиты чужого PR/MR, которых ещё нет локально).
private actor ListGitState {
    var branch = BranchStatus(head: ObjectID("1111111111111111111111111111111111111111"), name: "feature")
    var refs: [Ref] = []
    var remotes = [Remote(name: "origin", fetchURL: "git@github.com:octo/app.git", pushURL: "git@github.com:octo/app.git")]
    var hasPullRequestObjects = false
    var fetches: [FetchOptions] = []
    var diffTargets: [DiffTarget] = []
    var fetchError: GitError?

    func set(branch: BranchStatus) { self.branch = branch }
    func set(refs: [Ref]) { self.refs = refs }
    func set(remotes: [Remote]) { self.remotes = remotes }
    func setObjectsPresent() { hasPullRequestObjects = true }
    func failFetch(_ error: GitError) { fetchError = error }

    func fetch(_ options: FetchOptions) throws {
        fetches.append(options)
        if let fetchError { throw fetchError }
        hasPullRequestObjects = true
        if !refs.contains(where: { $0.fullName == "refs/remotes/origin/main" }) {
            refs.append(Ref(fullName: "refs/remotes/origin/main", kind: .remoteBranch, target: ObjectID(baseSHA)))
        }
    }

    func diff(_ target: DiffTarget) throws -> [FileDiff] {
        diffTargets.append(target)
        guard hasPullRequestObjects else { throw GitError(kind: .commandFailed, message: "bad object") }
        return [
            FileDiff(oldPath: "a.swift", newPath: "a.swift", change: .modified),
            FileDiff(oldPath: "old.swift", newPath: "new.swift", change: .renamed),
            FileDiff(oldPath: nil, newPath: "added.swift", change: .added),
        ]
    }
}

private struct ListGit: GitClient {
    let state: ListGitState

    func status() async throws -> WorkingTreeStatus { WorkingTreeStatus(branch: await state.branch, entries: []) }
    func inProgressOperation() async throws -> InProgressOperation { .none }
    func diff(_ target: DiffTarget, paths: [RepoPath], contextLines: Int) async throws -> [FileDiff] {
        try await state.diff(target)
    }
    func content(of path: RepoPath, at version: FileVersion) async throws -> [UInt8] { [] }
    func log(_ query: LogQuery) async throws -> [Commit] { [] }
    func refs() async throws -> [Ref] { await state.refs }
    func remotes() async throws -> [Remote] { await state.remotes }
    func stage(_ paths: [RepoPath]) async throws {}
    func unstage(_ paths: [RepoPath]) async throws {}
    func applyToIndex(_ patch: IndexPatch) async throws {}
    func discardWorkingTreeChanges(_ paths: [RepoPath]) async throws {}
    func commit(message: String, options: CommitOptions) async throws -> ObjectID { ObjectID("0") }
    func commit(_ changes: CommitChangeSet, message: String, options: CommitOptions) async throws -> ObjectID { ObjectID("0") }
    func fetch(_ options: FetchOptions) async throws { try await state.fetch(options) }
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

/// Фейковый хостинг: список, CI по коммиту, пользователь. Вызывается последовательно с главного актора.
private final class FakeListing: PullRequestListing, HostingAccountReading, @unchecked Sendable {
    var items: [PullRequestListItem] = []
    var ci: [String: CIStatus] = [:]
    var listError: HostingError?
    var username = "me"
    private(set) var listCalls = 0
    private(set) var ciRequests: [String] = []

    func openPullRequests(on connection: HostingConnection) async throws -> [PullRequestListItem] {
        listCalls += 1
        if let listError { throw listError }
        return items
    }

    func ciStatus(forCommit sha: String, on connection: HostingConnection) async throws -> CIStatus {
        ciRequests.append(sha)
        return ci[sha] ?? .empty
    }

    func account(on target: HostingTarget, token: HostingToken) async throws -> HostingAccount {
        HostingAccount(username: username)
    }
}

private let connection = HostingConnection(
    target: HostingTarget(kind: .github, host: "github.com", projectPath: "octo/app"),
    token: HostingToken(value: "tok_SECRET", source: .githubCLI))

private func item(
    _ number: Int, source: String, author: String = "someone", reviewers: [String] = [], head: String? = headSHA,
    base: String? = baseSHA
) -> PullRequestListItem {
    PullRequestListItem(
        pullRequest: PullRequest(
            number: number, title: "PR \(number)", sourceBranch: source, targetBranch: "main",
            webURL: "https://github.com/octo/app/pull/\(number)"),
        author: author, reviewers: reviewers, headSHA: head, baseSHA: base)
}

@MainActor
@Suite struct PullRequestListModelTests {
    fileprivate let state = ListGitState()
    fileprivate let hosting = FakeListing()

    private func makeModel(
        connected: Bool = true, mode: CommitFileListViewModeModel? = nil,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { _ in }
    ) -> PullRequestListModel {
        let repository = Repository(root: RepositoryRoot(path: "/repo"), git: ListGit(state: state))
        return PullRequestListModel(
            repository: repository, connect: { _ in connected ? connection : nil }, listing: hosting,
            accounts: hosting, fileListMode: mode, sleep: sleep)
    }

    @Test func loadsListUserAndCIOfCurrentBranchPullRequest() async {
        hosting.items = [item(2, source: "other"), item(1, source: "feature", author: "ME")]
        hosting.ci[headSHA] = CIStatus(checks: [
            CICheck(name: "build", state: .success), CICheck(name: "test", state: .running),
        ])
        let model = makeModel()
        await model.load()
        #expect(model.phase == .ready)
        #expect(model.user == "me")
        #expect(model.items.map(\.id) == [2, 1])
        #expect(model.currentBranchItem?.id == 1)
        #expect(model.currentBranchCommit == ObjectID(headSHA))
        #expect(model.currentBranchCI?.state == .running)
        #expect(model.nextRefreshInterval == PullRequestListModel.activeRefreshInterval)
        #expect(model.kindName == "Pull Requests")
    }

    @Test func currentBranchWithoutPullRequestUsesUpstreamCommit() async {
        await state.set(branch: BranchStatus(head: ObjectID(headSHA), name: "feature", upstream: "origin/feature"))
        await state.set(refs: [Ref(fullName: "refs/remotes/origin/feature", kind: .remoteBranch, target: ObjectID(upstreamSHA))])
        hosting.ci[upstreamSHA] = CIStatus(checks: [CICheck(name: "ci", state: .failure)])
        let model = makeModel()
        await model.load()
        #expect(model.currentBranchItem == nil)
        #expect(model.currentBranchCommit == ObjectID(upstreamSHA))
        #expect(model.currentBranchCI?.state == .failure)
        #expect(model.nextRefreshInterval == PullRequestListModel.idleRefreshInterval)
    }

    @Test func createAvailableOnBranchWithoutPullRequest() async {
        let model = makeModel()
        #expect(model.createAvailability == .available)
        await model.load()
        #expect(model.createAvailability == .available)
        #expect(model.createActionTitle == "Create Pull Request…")
    }

    @Test func createUnavailableWhenBranchHasOpenPullRequest() async {
        hosting.items = [item(7, source: "feature")]
        let model = makeModel()
        await model.load()
        #expect(model.createAvailability == .unavailable("PR #7 is already open for feature"))
        #expect(!model.createAvailability.isAvailable)
        #expect(model.createAvailability.reason == "PR #7 is already open for feature")
    }

    @Test func createUnavailableOnDetachedHead() async {
        await state.set(branch: BranchStatus(head: ObjectID(headSHA), name: nil))
        let model = makeModel()
        await model.load()
        #expect(model.createAvailability == .unavailable("Cannot create from a detached HEAD"))
    }

    @Test func createStaysAvailableWithoutToken() async {
        let model = makeModel(connected: false)
        await model.load()
        guard case .unavailable = model.phase else {
            Issue.record("expected unavailable phase")
            return
        }
        #expect(model.createAvailability == .available)
    }

    @Test func createTitleNamesMergeRequestOnGitLab() async {
        let gitlab = HostingConnection(
            target: HostingTarget(kind: .gitlab, host: "gitlab.com", projectPath: "octo/app"),
            token: HostingToken(value: "tok", source: .githubCLI))
        let repository = Repository(root: RepositoryRoot(path: "/repo"), git: ListGit(state: state))
        let model = PullRequestListModel(
            repository: repository, connect: { _ in gitlab }, listing: hosting, accounts: hosting, sleep: { _ in })
        await model.load()
        #expect(model.createActionTitle == "Create Merge Request…")
        hosting.items = [item(3, source: "feature")]
        await model.load()
        #expect(model.createAvailability.reason == "MR #3 is already open for feature")
    }

    @Test func filtersByAuthorAndRequestedReviewer() async {
        hosting.items = [
            item(1, source: "a", author: "me"), item(2, source: "b", reviewers: ["Me"]), item(3, source: "c"),
        ]
        let model = makeModel()
        await model.load()
        #expect(model.visibleItems.map(\.id) == [1, 2, 3])
        model.filter = .mine
        #expect(model.visibleItems.map(\.id) == [1])
        model.filter = .reviewRequested
        #expect(model.visibleItems.map(\.id) == [2])
    }

    @Test func unavailableWithoutRemoteOrConnection() async {
        await state.set(remotes: [])
        let model = makeModel()
        await model.load()
        #expect(model.phase == .unavailable("The repository has no remotes. Add one with git remote add."))

        await state.set(remotes: [Remote(name: "origin", fetchURL: "/tmp/x", pushURL: "/tmp/x")])
        let disconnected = makeModel(connected: false)
        await disconnected.load()
        guard case .unavailable(let message) = disconnected.phase else {
            Issue.record("expected unavailable")
            return
        }
        #expect(message.contains("Git → Remotes…"))
        #expect(hosting.listCalls == 0)
    }

    @Test func refreshFailureKeepsListAndReportsWithoutToken() async {
        hosting.items = [item(1, source: "a")]
        let model = makeModel()
        await model.load()
        hosting.listError = HostingError(kind: .unauthorized, statusCode: 401, message: "Bad credentials")
        await model.load()
        #expect(model.phase == .ready)
        #expect(model.items.map(\.id) == [1])
        let failure = model.failure ?? ""
        #expect(failure.contains("not allowed"))
        #expect(!failure.contains("SECRET"))
    }

    @Test func firstLoadFailureIsUnavailable() async {
        hosting.listError = HostingError(kind: .networkUnavailable)
        let model = makeModel()
        await model.load()
        #expect(model.phase == .unavailable("The server is unreachable"))
    }

    @Test func selectFetchesMissingCommitsAndListsFiles() async {
        hosting.items = [item(7, source: "other")]
        hosting.ci[headSHA] = CIStatus(checks: [CICheck(name: "lint", state: .success)])
        let model = makeModel()
        await model.load()
        await model.select(7)
        #expect(model.selectedItem?.id == 7)
        #expect(model.selectedCI?.state == .success)
        #expect(model.files == .loaded)
        #expect(
            model.fileList.files == [
                CommitFile(path: "a.swift", change: .modified),
                CommitFile(path: "new.swift", oldPath: "old.swift", change: .renamed),
                CommitFile(path: "added.swift", change: .added),
            ])
        let fetches = await state.fetches
        #expect(fetches == [FetchOptions(remote: "origin", prune: false, refspecs: ["refs/pull/7/head", "refs/heads/main"])])
        #expect(
            model.diffTab(for: "a.swift")?.source(in: nil)
                == .range(base: ObjectID(baseSHA), head: ObjectID(headSHA), "a.swift"))
        #expect(model.diffTab(for: "a.swift")?.title == "a.swift @ #7")
        #expect(model.diffTab(for: "a.swift")?.toolTip == "a.swift\nPR #7")
        #expect(model.diffTab(for: "missing.swift") == nil)
    }

    /// Список PR/MR — общее состояние списка файлов: порядок и соседи те же, что в Git log.
    @Test func neighborFilesFollowTheVisibleOrderAndTheShownPullRequest() async throws {
        await state.setObjectsPresent()
        hosting.items = [item(7, source: "other"), item(8, source: "other")]
        let mode = CommitFileListViewModeModel()
        mode.toggle()  // плоский список — порядок git
        let model = makeModel(mode: mode)
        await model.load()
        #expect(model.diffTab(for: "a.swift") == nil)  // файлы не загружены
        await model.select(7)
        let tab = try #require(model.diffTab(for: "a.swift"))
        #expect(model.neighborFile(in: tab, direction: .forward) == "new.swift")
        #expect(model.neighborFile(in: try #require(model.diffTab(for: "new.swift")), direction: .backward) == "a.swift")
        #expect(model.neighborFile(in: tab, direction: .backward) == nil)
        #expect(model.neighborFile(in: try #require(model.diffTab(for: "added.swift")), direction: .forward) == nil)
        mode.toggle()  // дерево: тот же общий порядок, что у коммита
        #expect(
            model.neighborFile(in: tab, direction: .forward)
                == model.fileList.neighbor(of: "a.swift", direction: .forward))
        // Вкладка коммита лога и вкладка другого PR соседей из этого списка не получают.
        #expect(model.neighborFile(in: DiffTab.commit(ObjectID(headSHA), "a.swift"), direction: .forward) == nil)
        await model.select(8)
        #expect(model.neighborFile(in: tab, direction: .forward) == nil)
    }

    @Test func selectionAndCollapsedDirectoriesSurviveRefreshWithTheSameHead() async {
        await state.setObjectsPresent()
        hosting.items = [item(7, source: "other"), item(8, source: "other")]
        let model = makeModel()
        await model.load()
        await model.select(7)
        model.fileList.selectFile("a.swift")
        model.fileList.setDirectory("dir", expanded: false)
        await model.load()
        await model.select(7)
        #expect(model.fileList.selectedFile == "a.swift")
        #expect(model.fileList.collapsedDirectories == ["dir"])
        // Новый push: прежний дифф уже не тот — выделение снимается, каталоги остаются.
        hosting.items = [item(7, source: "other", head: String(repeating: "d", count: 40)), item(8, source: "other")]
        await model.load()
        #expect(model.files == .loaded)
        #expect(model.fileList.selectedFile == nil)
        #expect(model.fileList.collapsedDirectories == ["dir"])
        await model.select(8)
        #expect(model.fileList.collapsedDirectories.isEmpty)
        await model.select(nil)
        #expect(model.fileList.files == nil)
    }

    /// PR перенацелен: голова та же, base другой — список и вкладки должны быть по новой базе.
    @Test func changedBaseRereadsFilesOnRefresh() async {
        await state.setObjectsPresent()
        hosting.items = [item(7, source: "other")]
        let model = makeModel()
        await model.load()
        await model.select(7)
        model.fileList.selectFile("a.swift")
        model.fileList.setDirectory("dir", expanded: false)
        let tab = model.diffTab(for: "a.swift")
        hosting.items = [item(7, source: "other", base: upstreamSHA)]
        await model.load()
        #expect(
            await state.diffTargets.last == .range(base: ObjectID(upstreamSHA), head: ObjectID(headSHA)))
        #expect(model.diffTab(for: "a.swift")?.source(in: nil)
            == .range(base: ObjectID(upstreamSHA), head: ObjectID(headSHA), "a.swift"))
        #expect(model.fileList.selectedFile == nil, "прежний дифф уже не тот")
        #expect(model.fileList.collapsedDirectories == ["dir"])
        #expect(tab.map(model.shows) == false)
        await model.load()
        #expect(await state.diffTargets.count == 2, "те же base и head не перечитываются")
    }

    /// GitLab не сообщает base в списке: смену цели видно по имени ветки.
    @Test func changedTargetBranchWithoutBaseRereadsFiles() async {
        await state.set(refs: [
            Ref(fullName: "refs/remotes/origin/main", kind: .remoteBranch, target: ObjectID(baseSHA)),
            Ref(fullName: "refs/remotes/origin/release", kind: .remoteBranch, target: ObjectID(upstreamSHA)),
        ])
        await state.setObjectsPresent()
        hosting.items = [item(3, source: "other", base: nil)]
        let model = makeModel()
        await model.load()
        await model.select(3)
        await model.load()
        #expect(await state.fetches.count == 1)
        var retargeted = item(3, source: "other", base: nil)
        retargeted.pullRequest.targetBranch = "release"
        hosting.items = [retargeted]
        await model.load()
        #expect(await state.fetches.count == 2)
        #expect(model.diffTab(for: "a.swift")?.source(in: nil)
            == .range(base: ObjectID(upstreamSHA), head: ObjectID(headSHA), "a.swift"))
    }

    @Test func gitLabTabTitleNamesTheMergeRequest() async {
        await state.setObjectsPresent()
        let gitlab = HostingConnection(
            target: HostingTarget(kind: .gitlab, host: "gitlab.com", projectPath: "octo/app"),
            token: HostingToken(value: "tok", source: .githubCLI))
        hosting.items = [item(3, source: "other")]
        let repository = Repository(root: RepositoryRoot(path: "/repo"), git: ListGit(state: state))
        let model = PullRequestListModel(
            repository: repository, connect: { _ in gitlab }, listing: hosting, accounts: hosting, sleep: { _ in })
        await model.load()
        await model.select(3)
        #expect(model.diffTab(for: "a.swift")?.title == "a.swift @ #3")
        #expect(model.diffTab(for: "a.swift")?.toolTip == "a.swift\nMR #3")
    }

    @Test func selectUsesLocalObjectsWithoutFetch() async {
        await state.setObjectsPresent()
        hosting.items = [item(7, source: "other")]
        let model = makeModel()
        await model.load()
        await model.select(7)
        #expect(await state.fetches.isEmpty)
        #expect(await state.diffTargets == [.range(base: ObjectID(baseSHA), head: ObjectID(headSHA))])
    }

    @Test func gitLabWithoutBaseUsesRemoteTargetBranch() async {
        await state.set(refs: [Ref(fullName: "refs/remotes/origin/main", kind: .remoteBranch, target: ObjectID(upstreamSHA))])
        await state.setObjectsPresent()
        hosting.items = [item(3, source: "other", base: nil)]
        let model = makeModel()
        await model.load()
        await model.select(3)
        // Без базы от хостинга локальная ветка цели могла отстать: сначала fetch.
        #expect(await state.fetches.count == 1)
        #expect(await state.diffTargets == [.range(base: ObjectID(upstreamSHA), head: ObjectID(headSHA))])
    }

    @Test func forkPullRequestWithSameBranchNameIsNotCurrentBranch() async {
        hosting.items = [item(5, source: "feature", author: "someone")]
        hosting.items[0].isFromSameRepository = false
        let model = makeModel()
        await model.load()
        #expect(model.currentBranchItem == nil)
        #expect(model.currentBranchCommit == ObjectID("1111111111111111111111111111111111111111"))
        #expect(!hosting.ciRequests.contains(headSHA))
    }

    @Test func renamedFileDiffKeepsOldPath() async {
        await state.setObjectsPresent()
        hosting.items = [item(7, source: "other")]
        let model = makeModel()
        await model.load()
        await model.select(7)
        let source = model.diffTab(for: "new.swift")?.source(in: nil)
        #expect(source == .range(base: ObjectID(baseSHA), head: ObjectID(headSHA), "new.swift", oldPath: "old.swift"))
        #expect(source?.path == "new.swift")
    }

    @Test func failedFilesAreNotRefetchedOnRefreshWithSameHead() async {
        await state.failFetch(GitError(kind: .networkUnavailable, message: "offline"))
        hosting.items = [item(7, source: "other")]
        let model = makeModel()
        await model.load()
        await model.select(7)
        #expect(await state.fetches.count == 1)
        await model.load()
        await model.load()
        #expect(await state.fetches.count == 1)
        // Голова сменилась (новый push) — файлы перечитываются.
        hosting.items = [item(7, source: "other", head: String(repeating: "d", count: 40))]
        await model.load()
        #expect(await state.fetches.count == 2)
    }

    @Test func fetchFailureAndInvalidHeadAreReported() async {
        await state.failFetch(GitError(kind: .networkUnavailable, message: "offline"))
        hosting.items = [item(7, source: "other"), item(8, source: "x", head: "--output=/tmp/pwn")]
        let model = makeModel()
        await model.load()
        await model.select(7)
        guard case .failed(let message) = model.files else {
            Issue.record("expected failure")
            return
        }
        #expect(message.hasPrefix("Cannot fetch the commits"))
        await model.select(8)
        #expect(model.files == .failed("The server did not report the commits of this PR."))
        #expect(model.selectedCI == nil)
        #expect(!hosting.ciRequests.contains("--output=/tmp/pwn"))
    }

    @Test func targetBranchFromServerCannotWriteRefs() async {
        var malicious = item(7, source: "other", base: nil)
        malicious.pullRequest.targetBranch = "x:refs/heads/main"
        hosting.items = [malicious]
        let model = makeModel()
        await model.load()
        await model.select(7)
        #expect(await state.fetches.isEmpty)
        #expect(model.files == .failed("The target branch name \"x:refs/heads/main\" is not a valid branch name."))
    }

    @Test func showSelectsCreatedPullRequestAndSwitchesFilter() async {
        hosting.items = [item(9, source: "feature", author: "other")]
        let model = makeModel()
        model.filter = .mine
        await model.show(hosting.items[0].pullRequest)
        #expect(model.filter == .all)
        #expect(model.selectedNumber == 9)
    }

    @Test func closedSelectionIsClearedOnRefresh() async {
        await state.setObjectsPresent()
        hosting.items = [item(7, source: "other")]
        let model = makeModel()
        await model.load()
        await model.select(7)
        hosting.items = []
        await model.load()
        #expect(model.selectedNumber == nil)
        #expect(model.files == nil)
    }

    @Test func autoRefreshReloadsUntilCancelled() async {
        let sleeps = SleepRecorder()
        let model = makeModel(sleep: { duration in try await sleeps.sleep(duration) })
        let task = Task { await model.runAutoRefresh() }
        await sleeps.waitForCount(3)
        task.cancel()
        await task.value
        #expect(hosting.listCalls >= 2)
        #expect(await sleeps.durations.first == PullRequestListModel.idleRefreshInterval)
    }
}

/// Пауза автообновления без реального времени: записывает интервал и сразу возвращается;
/// после отмены задачи бросает `CancellationError`, как `Task.sleep`.
private actor SleepRecorder {
    private(set) var durations: [Duration] = []
    private var waiters: [(Int, CheckedContinuation<Void, Never>)] = []

    func sleep(_ duration: Duration) async throws {
        durations.append(duration)
        let count = durations.count
        waiters.removeAll { target, continuation in
            guard count >= target else { return false }
            continuation.resume()
            return true
        }
        await Task.yield()
        try Task.checkCancellation()
    }

    func waitForCount(_ count: Int) async {
        if durations.count >= count { return }
        await withCheckedContinuation { waiters.append((count, $0)) }
    }
}

@Suite struct PullRequestListRulesTests {
    @Test func combinedCIStatePrefersFailures() {
        #expect(CIState.combined([]) == .none)
        #expect(CIState.combined([.success, .skipped]) == .success)
        #expect(CIState.combined([.skipped]) == .skipped)
        #expect(CIState.combined([.success, .pending]) == .pending)
        #expect(CIState.combined([.pending, .running]) == .running)
        #expect(CIState.combined([.running, .canceled]) == .canceled)
        #expect(CIState.combined([.canceled, .failure, .success]) == .failure)
        #expect(CIStatus.empty.state == .none)
    }

    @Test func fullHexAcceptsOnlyCompleteObjectIDs() {
        #expect(ObjectID.fullHex(String(repeating: "A", count: 40)) == ObjectID(String(repeating: "a", count: 40)))
        #expect(ObjectID.fullHex(String(repeating: "0", count: 64)) != nil)
        #expect(ObjectID.fullHex("abc123") == nil)
        #expect(ObjectID.fullHex("--output=" + String(repeating: "a", count: 31)) == nil)
        #expect(ObjectID.fullHex(String(repeating: "g", count: 40)) == nil)
    }

    @Test func pullRequestHeadRefs() {
        #expect(HostingKind.github.pullRequestHeadRef(5) == "refs/pull/5/head")
        #expect(HostingKind.gitlab.pullRequestHeadRef(5) == "refs/merge-requests/5/head")
    }

    @Test func remoteChoice() {
        let origin = Remote(name: "origin", fetchURL: "o", pushURL: "o")
        let fork = Remote(name: "my/fork", fetchURL: "f", pushURL: "f")
        let other = Remote(name: "other", fetchURL: "x", pushURL: "x")
        #expect(PullRequestListModel.pullRequestRemote(upstream: "my/fork/feature", among: [origin, fork]) == fork)
        #expect(PullRequestListModel.pullRequestRemote(upstream: nil, among: [other, origin]) == origin)
        #expect(PullRequestListModel.pullRequestRemote(upstream: nil, among: [other]) == other)
        #expect(PullRequestListModel.pullRequestRemote(upstream: nil, among: []) == nil)
    }

    @Test func ciCommitFallsBackToHead() {
        let head = ObjectID(headSHA)
        #expect(PullRequestListModel.ciCommit(branch: BranchStatus(head: head, name: "f"), pullRequest: nil, refs: []) == head)
        #expect(PullRequestListModel.ciCommit(branch: nil, pullRequest: nil, refs: []) == nil)
    }
}
