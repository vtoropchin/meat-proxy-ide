import AppKit
import Core
import SwiftUI
import Testing
@testable import UI

/// git с одним remote на github.com и веткой `feature` без upstream.
private struct RemoteStubGit: GitClient {
    func status() async throws -> WorkingTreeStatus { WorkingTreeStatus(branch: BranchStatus(name: "feature"), entries: []) }
    func inProgressOperation() async throws -> InProgressOperation { .none }
    func diff(_ target: DiffTarget, paths: [RepoPath], contextLines: Int) async throws -> [FileDiff] { [] }
    func content(of path: RepoPath, at version: FileVersion) async throws -> [UInt8] { [] }
    func log(_ query: LogQuery) async throws -> [Commit] {
        let signature = Signature(name: "A", email: "a@example.com", timestamp: 0)
        return [Commit(id: ObjectID("c1"), parents: [], author: signature, committer: signature, subject: "Add feature")]
    }
    func refs() async throws -> [Ref] {
        [Ref(fullName: "refs/remotes/origin/main", kind: .remoteBranch, target: ObjectID("a"))]
    }
    func remotes() async throws -> [Remote] {
        [Remote(name: "origin", fetchURL: "https://github.com/octo/app.git", pushURL: "https://github.com/octo/app.git")]
    }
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
    func control(_ operation: InProgressOperation, _ action: OperationControl) async throws {}
    func cherryPick(_ commit: ObjectID, mainline: Int?) async throws {}
    func revert(_ commit: ObjectID, mainline: Int?) async throws {}
}

/// Хостинг-заглушка: сеть не используется.
private struct StubHosting: HostedRepositoryReading, PullRequestCreating {
    func defaultBranch(on connection: HostingConnection) async throws -> String { "main" }
    func createPullRequest(_ draft: PullRequestDraft, on connection: HostingConnection) async throws -> PullRequest {
        PullRequest(
            number: 5, title: draft.title, sourceBranch: draft.sourceBranch, targetBranch: draft.targetBranch,
            isDraft: draft.isDraft, webURL: "https://github.com/octo/app/pull/5")
    }
}

private let connection = HostingConnection(
    target: HostingTarget(kind: .github, host: "github.com", projectPath: "octo/app"),
    token: HostingToken(value: "tok", source: .githubCLI))

@MainActor
@Suite(.serialized) struct CreatePullRequestSheetTests {
    private func makeModel(git: any GitClient = RemoteStubGit()) -> CreatePullRequestModel {
        CreatePullRequestModel(
            repository: Repository(root: RepositoryRoot(path: "/tmp/meatproxyide-pr-test"), git: git),
            connect: { _ in connection }, hostedRepository: StubHosting(), creator: StubHosting())
    }

    private func render(_ model: CreatePullRequestModel) -> NSWindow {
        let window = CreatePullRequestSheet.makeWindow(model) { _ in }
        window.contentView?.layoutSubtreeIfNeeded()
        return window
    }

    @Test func commandIsInGitMenuWithoutIssues() {
        let model = makeModel()
        let registry = CommandRegistry.standard.registering([Command.createPullRequest { _ in model }])
        #expect(registry.catalog(keymap: .jetBrainsMacOS).issues.isEmpty)
        let controller = CommandController(registry: registry, keymap: .jetBrainsMacOS) {
            CommandContext(windows: nil, projectWindow: nil)
        }
        let menu = controller.makeMainMenu(appName: "App")
        let item = menu.items.lazy.compactMap { $0.submenu?.items.first { $0.commandID == .createPullRequest } }.first
        #expect(item?.title == "Create Pull Request…")
        #expect(item?.menu?.title == "Git")
        // Без окна проекта команда недоступна.
        #expect(item.map { controller.validateMenuItem($0) } == false)
    }

    @Test func sheetRendersEveryPhase() async {
        let model = makeModel()
        let window = render(model)
        #expect((window.contentView?.fittingSize.width ?? 0) > 0)

        await model.load()
        #expect(model.phase == .ready)
        #expect(model.title == "Add feature")
        window.contentView?.layoutSubtreeIfNeeded()

        var opened: PullRequest?
        model.onCreated = { opened = $0 }
        await model.create()
        #expect(opened?.number == 5)
        window.contentView?.layoutSubtreeIfNeeded()
        #expect((window.contentView?.fittingSize.height ?? 0) > 0)

        let unavailable = makeModel(git: StubGit())
        await unavailable.load()
        guard case .unavailable = unavailable.phase else { Issue.record("\(unavailable.phase)"); return }
        _ = render(unavailable)
    }
}
