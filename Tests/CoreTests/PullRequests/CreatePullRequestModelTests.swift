import Testing
@testable import Core

/// Фейковый git: ветка, ссылки, remote, коммиты для лога и журнал push.
private actor PRGitState {
    var branch = BranchStatus(head: ObjectID("bbb"), name: "feature/login-form")
    var refs: [Ref] = []
    var remotes = [Remote(name: "origin", fetchURL: "git@github.com:octo/app.git", pushURL: "git@github.com:octo/app.git")]
    var commits: [Commit] = []
    var logQueries: [LogQuery] = []
    var pushes: [PushOptions] = []
    var pushError: GitError?

    func set(branch: BranchStatus) { self.branch = branch }
    func set(refs: [Ref]) { self.refs = refs }
    func set(remotes: [Remote]) { self.remotes = remotes }
    func set(commits: [Commit]) { self.commits = commits }
    func failPush(_ error: GitError) { pushError = error }

    /// Коммиты по диапазону (`origin/develop..HEAD`); нет — `commits`.
    var commitsByRange: [String: [Commit]] = [:]
    /// Диапазон, чтение которого ждёт `release()`.
    var heldRange: String?
    private var held: CheckedContinuation<Void, Never>?

    func set(commits: [Commit], for range: String) { commitsByRange[range] = commits }
    func hold(_ range: String) { heldRange = range }
    func isHolding() -> Bool { held != nil }
    func release() {
        held?.resume()
        held = nil
    }

    func log(_ query: LogQuery) async -> [Commit] {
        logQueries.append(query)
        guard case .revisions(let revisions) = query.revisions, let range = revisions.first else { return commits }
        if range == heldRange {
            heldRange = nil
            await withCheckedContinuation { held = $0 }
        }
        return commitsByRange[range] ?? commits
    }

    func push(_ options: PushOptions) throws {
        pushes.append(options)
        if let error = pushError { throw error }
        // Push публикует ветку: появляется remote-ветка и upstream.
        let remote = options.remote ?? "origin"
        let name = branch.name ?? ""
        if !refs.contains(where: { $0.fullName == "refs/remotes/\(remote)/\(name)" }) {
            refs.append(remoteRef("\(remote)/\(name)"))
        }
        branch.upstream = "\(remote)/\(name)"
        branch.ahead = 0
        branch.behind = 0
    }
}

private func remoteRef(_ name: String) -> Ref {
    Ref(fullName: "refs/remotes/\(name)", kind: .remoteBranch, target: ObjectID("aaa"))
}

private func commit(_ id: String, _ subject: String, body: String = "") -> Commit {
    let signature = Signature(name: "A", email: "a@example.com", timestamp: 0)
    return Commit(id: ObjectID(id), parents: [], author: signature, committer: signature, subject: subject, body: body)
}

private struct PRGit: GitClient {
    let state: PRGitState

    func status() async throws -> WorkingTreeStatus { WorkingTreeStatus(branch: await state.branch, entries: []) }
    func inProgressOperation() async throws -> InProgressOperation { .none }
    func diff(_ target: DiffTarget, paths: [RepoPath], contextLines: Int) async throws -> [FileDiff] { [] }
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

/// Фейковый хостинг: ветка по умолчанию, созданные PR/MR, ошибка создания.
/// Тесты обращаются к нему последовательно с главного актора — блокировка не нужна.
private final class FakeHosting: HostedRepositoryReading, PullRequestCreating, @unchecked Sendable {
    var defaultBranchValue: String? = "main"
    var createError: HostingError?
    private(set) var created: [(PullRequestDraft, HostingConnection)] = []

    func defaultBranch(on connection: HostingConnection) async throws -> String {
        guard let value = defaultBranchValue else { throw HostingError(kind: .notFound) }
        return value
    }

    func createPullRequest(_ draft: PullRequestDraft, on connection: HostingConnection) async throws -> PullRequest {
        if let error = createError { throw error }
        created.append((draft, connection))
        return PullRequest(
            number: 42, title: draft.title, body: draft.body, sourceBranch: draft.sourceBranch,
            targetBranch: draft.targetBranch, isDraft: draft.isDraft,
            webURL: "https://github.com/octo/app/pull/42")
    }
}

private let connection = HostingConnection(
    target: HostingTarget(kind: .github, host: "github.com", projectPath: "octo/app"),
    token: HostingToken(value: "tok_SECRET", source: .githubCLI))

@MainActor
@Suite struct CreatePullRequestModelTests {
    fileprivate let state = PRGitState()
    fileprivate let hosting = FakeHosting()

    private func makeModel(connected: Bool = true) async -> CreatePullRequestModel {
        let repository = Repository(root: RepositoryRoot(path: "/repo"), git: PRGit(state: state))
        return CreatePullRequestModel(
            repository: repository, connect: { _ in connected ? connection : nil },
            hostedRepository: hosting, creator: hosting)
    }

    @Test func singleCommitGivesTitleAndBodyAndPublishIsNeeded() async {
        await state.set(refs: [remoteRef("origin/main"), remoteRef("origin/develop"), remoteRef("origin/HEAD")])
        await state.set(commits: [commit("c1", "Add login form", body: "Details\n")])
        let model = await makeModel()
        await model.load()
        #expect(model.phase == .ready)
        #expect(model.sourceBranch == "feature/login-form")
        #expect(model.targetBranches == ["develop", "main"])
        #expect(model.targetBranch == "main")
        #expect(model.title == "Add login form")
        #expect(model.body == "Details")
        #expect(model.pushRequirement == .publish)
        #expect(model.pushBeforeCreate)
        #expect(model.kindName == "Pull Request")
        #expect(await state.logQueries.last?.revisions == .revisions(["origin/main..HEAD"]))
    }

    @Test func severalCommitsGiveBranchTitleAndSubjectList() async {
        await state.set(refs: [remoteRef("origin/main")])
        await state.set(commits: [commit("c2", "Second"), commit("c1", "First")])
        let model = await makeModel()
        await model.load()
        #expect(model.title == "Login form")
        #expect(model.body == "- First\n- Second")
    }

    @Test func createPushesBranchWithUpstreamThenCreatesDraft() async throws {
        await state.set(refs: [remoteRef("origin/main")])
        await state.set(commits: [commit("c1", "Add login form")])
        let model = await makeModel()
        var opened: PullRequest?
        model.onCreated = { opened = $0 }
        await model.load()
        model.isDraft = true
        model.body = "Please review"
        await model.create()

        #expect(await state.pushes == [PushOptions(remote: "origin", refspec: "feature/login-form", setUpstream: true)])
        let (draft, used) = try #require(hosting.created.first)
        #expect(draft == PullRequestDraft(
            sourceBranch: "feature/login-form", targetBranch: "main", title: "Add login form", body: "Please review",
            isDraft: true))
        #expect(used == connection)
        guard case .created(let pr) = model.phase else { Issue.record("not created: \(model.phase)"); return }
        #expect(pr.number == 42)
        #expect(opened == pr)
        #expect(model.pushRequirement == .none)
    }

    @Test func upToDateBranchIsNotPushed() async {
        await state.set(branch: BranchStatus(
            head: ObjectID("bbb"), name: "feature/login-form", upstream: "origin/feature/login-form", ahead: 0, behind: 0))
        await state.set(refs: [remoteRef("origin/main"), remoteRef("origin/feature/login-form")])
        let model = await makeModel()
        await model.load()
        #expect(model.pushRequirement == .none)
        #expect(!model.pushBeforeCreate)
        #expect(model.targetBranches == ["main"])
        await model.create()
        #expect(await state.pushes.isEmpty)
        #expect(hosting.created.count == 1)
    }

    @Test func aheadBranchPushesWithoutChangingUpstream() async {
        await state.set(branch: BranchStatus(
            head: ObjectID("bbb"), name: "feature/login-form", upstream: "origin/feature/login-form", ahead: 2, behind: 0))
        await state.set(refs: [remoteRef("origin/main"), remoteRef("origin/feature/login-form")])
        let model = await makeModel()
        await model.load()
        #expect(model.pushRequirement == .ahead(2))
        await model.create()
        #expect(await state.pushes == [PushOptions(remote: "origin", refspec: "feature/login-form", setUpstream: false)])
    }

    @Test func userCanSkipPush() async {
        await state.set(refs: [remoteRef("origin/main")])
        let model = await makeModel()
        await model.load()
        model.pushBeforeCreate = false
        await model.create()
        #expect(await state.pushes.isEmpty)
        #expect(hosting.created.count == 1)
    }

    @Test func pushFailureKeepsFormAndDoesNotCallHosting() async {
        await state.set(refs: [remoteRef("origin/main")])
        await state.failPush(GitError(kind: .authenticationFailed, message: "denied"))
        let model = await makeModel()
        await model.load()
        await model.create()
        #expect(model.phase == .ready)
        #expect(model.failure != nil)
        #expect(hosting.created.isEmpty)
    }

    @Test func rejectedCreationExplainsExistingPullRequest() async {
        await state.set(branch: BranchStatus(
            head: ObjectID("bbb"), name: "feature/login-form", upstream: "origin/feature/login-form", ahead: 0, behind: 0))
        await state.set(refs: [remoteRef("origin/main"), remoteRef("origin/feature/login-form")])
        hosting.createError = HostingError(kind: .rejected, statusCode: 422, message: "A pull request already exists")
        let model = await makeModel()
        await model.load()
        await model.create()
        #expect(model.phase == .ready)
        let failure = try? #require(model.failure)
        #expect(failure?.contains("may already exist") == true)
        #expect(failure?.contains("SECRET") == false)
    }

    @Test func targetChangeRecomputesUneditedDefaultsOnly() async {
        await state.set(refs: [remoteRef("origin/main"), remoteRef("origin/develop")])
        await state.set(commits: [commit("c1", "One")])
        let model = await makeModel()
        await model.load()
        #expect(model.title == "One")
        model.body = "mine"
        await state.set(commits: [commit("c2", "Two"), commit("c1", "One")])
        await model.selectTarget("develop")
        #expect(model.title == "Login form")
        #expect(model.body == "mine")
        #expect(await state.logQueries.last?.revisions == .revisions(["origin/develop..HEAD"]))
    }

    @Test func slowLogOfPreviousTargetDoesNotOverwriteNewerTarget() async {
        await state.set(refs: [remoteRef("origin/main"), remoteRef("origin/develop"), remoteRef("origin/release")])
        await state.set(commits: [commit("c1", "Only main")], for: "origin/main..HEAD")
        await state.set(commits: [commit("d2", "D2"), commit("d1", "D1")], for: "origin/develop..HEAD")
        await state.set(commits: [commit("r1", "Only release")], for: "origin/release..HEAD")
        let model = await makeModel()
        await model.load()
        await state.hold("origin/develop..HEAD")
        let slow = Task { await model.selectTarget("develop") }
        while !(await state.isHolding()) { await Task.yield() }
        await model.selectTarget("release")
        await state.release()
        await slow.value
        #expect(model.targetBranch == "release")
        #expect(model.commits.map(\.subject) == ["Only release"])
        #expect(model.title == "Only release")
    }

    @Test func validationBlocksEmptyTitleAndSameBranch() async {
        await state.set(refs: [remoteRef("origin/main")])
        let model = await makeModel()
        await model.load()
        model.title = "  "
        #expect(model.problem == "Enter a title")
        #expect(!model.canCreate)
        model.title = "T"
        #expect(model.canCreate)
        await model.create()
        #expect(hosting.created.count == 1)
    }

    @Test func hostDefaultFallsBackToLocalMainOrMaster() async {
        hosting.defaultBranchValue = nil
        await state.set(refs: [remoteRef("origin/master"), remoteRef("origin/dev")])
        let model = await makeModel()
        await model.load()
        #expect(model.targetBranch == "master")
    }

    @Test func detachedHeadNoRemoteAndNoConnectionAreUnavailable() async {
        await state.set(branch: BranchStatus(head: ObjectID("bbb"), name: nil))
        var model = await makeModel()
        await model.load()
        guard case .unavailable = model.phase else { Issue.record("detached: \(model.phase)"); return }

        await state.set(branch: BranchStatus(head: ObjectID("bbb"), name: "x"))
        await state.set(remotes: [])
        model = await makeModel()
        await model.load()
        guard case .unavailable = model.phase else { Issue.record("no remote: \(model.phase)"); return }

        await state.set(remotes: [Remote(name: "origin", fetchURL: "/tmp/r", pushURL: "/tmp/r")])
        model = await makeModel(connected: false)
        await model.load()
        guard case .unavailable(let reason) = model.phase else { Issue.record("no connection: \(model.phase)"); return }
        #expect(reason.contains("Hosting Accounts"))
    }

    @Test func upstreamRemoteIsPreferred() async {
        await state.set(remotes: [
            Remote(name: "origin", fetchURL: "https://github.com/me/app", pushURL: "https://github.com/me/app"),
            Remote(name: "upstream", fetchURL: "https://github.com/octo/app", pushURL: "https://github.com/octo/app"),
        ])
        await state.set(branch: BranchStatus(
            head: ObjectID("bbb"), name: "fix", upstream: "upstream/fix", ahead: 0, behind: 0))
        await state.set(refs: [remoteRef("upstream/main"), remoteRef("upstream/fix"), remoteRef("origin/other")])
        let model = await makeModel()
        await model.load()
        #expect(model.remote?.name == "upstream")
        #expect(model.targetBranches == ["main"])
        #expect(model.pushRequirement == .none)
    }

    @Test func humanizeAndPushRules() {
        #expect(CreatePullRequestModel.humanize("feature/add-login_form") == "Add login form")
        #expect(CreatePullRequestModel.humanize("main") == "Main")
        let renamed = BranchStatus(name: "new", upstream: "origin/old", ahead: 0, behind: 0)
        #expect(CreatePullRequestModel.pushRequirement(branch: renamed, remote: "origin", remoteHasBranch: false) == .publish)
        let gone = BranchStatus(name: "x", upstream: "origin/x")
        #expect(CreatePullRequestModel.pushRequirement(branch: gone, remote: "origin", remoteHasBranch: true) == .publish)
    }

    @Test func gitLabNames() {
        #expect(HostingKind.gitlab.pullRequestName == "Merge Request")
        #expect(HostingKind.github.pullRequestAbbreviation == "PR")
    }
}
