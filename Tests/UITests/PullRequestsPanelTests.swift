import AppKit
import Core
import Foundation
import SwiftUI
import Testing
@testable import UI

private let headSHA = String(repeating: "a", count: 40)
private let baseSHA = String(repeating: "b", count: 40)

/// git с remote на github.com; коммиты PR есть локально.
private struct PanelGit: GitClient {
    func status() async throws -> WorkingTreeStatus {
        WorkingTreeStatus(branch: BranchStatus(head: ObjectID(headSHA), name: "feature"), entries: [])
    }
    func inProgressOperation() async throws -> InProgressOperation { .none }
    func diff(_ target: DiffTarget, paths: [RepoPath], contextLines: Int) async throws -> [FileDiff] {
        [FileDiff(oldPath: "a.txt", newPath: "a.txt", change: .modified)]
    }
    func content(of path: RepoPath, at version: FileVersion) async throws -> [UInt8] { [] }
    func log(_ query: LogQuery) async throws -> [Commit] { [] }
    func refs() async throws -> [Ref] { [] }
    func remotes() async throws -> [Remote] {
        [Remote(name: "origin", fetchURL: "git@github.com:octo/app.git", pushURL: "git@github.com:octo/app.git")]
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

/// Фейковый хостинг: один PR текущей ветки с идущим CI.
private struct PanelHosting: PullRequestListing, HostingAccountReading {
    func openPullRequests(on connection: HostingConnection) async throws -> [PullRequestListItem] {
        [
            PullRequestListItem(
                pullRequest: PullRequest(
                    number: 4, title: "Login form", sourceBranch: "feature", targetBranch: "main",
                    webURL: "https://github.com/octo/app/pull/4"),
                author: "me", headSHA: headSHA, baseSHA: baseSHA)
        ]
    }

    func ciStatus(forCommit sha: String, on connection: HostingConnection) async throws -> CIStatus {
        CIStatus(checks: [CICheck(name: "build", state: .success), CICheck(name: "test", state: .running)])
    }

    func account(on target: HostingTarget, token: HostingToken) async throws -> HostingAccount {
        HostingAccount(username: "me")
    }
}

private final class NoStore: WindowLayoutStore {
    func loadLayout(for project: ProjectLocation) -> WindowLayout? { nil }
    func saveLayout(_ layout: WindowLayout, for project: ProjectLocation) {}
}

@MainActor
private func makeModel(_ repository: Repository) -> PullRequestListModel {
    let connection = HostingConnection(
        target: HostingTarget(kind: .github, host: "github.com", projectPath: "octo/app"),
        token: HostingToken(value: "tok_SECRET", source: .githubCLI))
    // Автообновление в тестах не ждёт реального времени, но и не крутится вхолостую.
    return PullRequestListModel(
        repository: repository, connect: { _ in connection }, listing: PanelHosting(), accounts: PanelHosting(),
        sleep: { _ in try await Task.sleep(for: .seconds(3600)) })
}

@MainActor
private func waitUntil(_ condition: @MainActor () -> Bool) async {
    for _ in 0..<500 where !condition() {
        try? await Task.sleep(for: .milliseconds(10))
    }
}

@MainActor
@Suite struct PullRequestsPanelTests {
    @Test func createdPullRequestOpensPanelAndSelectsIt() async throws {
        let environment = ProjectWindowEnvironment(
            panels: PanelRegistry.standard.registering([.pullRequestsPanel { makeModel($0) }]),
            layoutStore: NoStore()
        ) { project in
            Repository(root: RepositoryRoot(path: project.path), git: PanelGit())
        }
        let controller = MainWindowController(project: ProjectLocation(path: "/tmp/pr-list"), environment: environment)
        controller.window?.setFrameAutosaveName("")
        #expect(controller.context.layout.zone(of: .pullRequests) == .left)

        // Панель ещё не создана: стандартный обработчик запоминает PR/MR и открывает панель.
        let created = PullRequest(
            number: 4, title: "Login form", sourceBranch: "feature", targetBranch: "main",
            webURL: "https://github.com/octo/app/pull/4")
        controller.context.openPullRequest(created)
        #expect(controller.context.layout.isShowing(.pullRequests))
        await waitUntil { findPanel(in: controller.window?.contentView) != nil }
        let panel = try #require(findPanel(in: controller.window?.contentView))
        await waitUntil { panel.model.files != nil && panel.model.files != .loading }
        #expect(controller.context.pendingPullRequest == nil)
        #expect(panel.model.selectedNumber == 4)
        #expect(panel.model.files == .loaded([.init(path: "a.txt", change: .modified)]))
        // Статус CI текущей ветки — в панели, без браузера.
        #expect(panel.model.currentBranchItem?.id == 4)
        #expect(panel.model.currentBranchCI?.state == .running)
        #expect(panel.isAutoRefreshing)

        controller.close()
        #expect(!panel.isAutoRefreshing)
    }

    @Test func panelViewRendersReadyStateWithoutInteraction() async throws {
        let repository = Repository(root: RepositoryRoot(path: "/r"), git: PanelGit())
        let model = makeModel(repository)
        await model.load()
        await model.select(4)
        let view = NSHostingView(rootView: PullRequestsView(model: model, openDiff: { _ in }))
        view.frame = NSRect(x: 0, y: 0, width: 360, height: 600)
        view.layoutSubtreeIfNeeded()
        #expect(view.fittingSize.width > 0)
        #expect(model.diffSource(for: .init(path: "a.txt", change: .modified))
            == .range(base: ObjectID(baseSHA), head: ObjectID(headSHA), "a.txt"))
    }

    @Test func diffWindowShowsRangeSource() throws {
        let repository = Repository(root: RepositoryRoot(path: "/r"), git: PanelGit())
        let window = PullRequestDiffWindowController(reader: repository.reader)
        let source = DiffSource.range(base: ObjectID(baseSHA), head: ObjectID(headSHA), "a.txt")
        window.show(source, number: 4)
        #expect(window.window?.title == "#4: a.txt")
        #expect(window.viewer.source == source)
        window.close()
    }

    @Test func browserLinksAreHTTPOnly() {
        #expect(BrowserLink.url("https://github.com/octo/app/pull/4") != nil)
        #expect(BrowserLink.url("http://git.corp/x") != nil)
        #expect(BrowserLink.url("file:///etc/passwd") == nil)
        #expect(BrowserLink.url("javascript:alert(1)") == nil)
        #expect(BrowserLink.url(nil) == nil)
    }

    @Test func ciSummaries() {
        #expect(CIText.summary(.empty) == "No checks")
        #expect(
            CIText.summary(CIStatus(checks: [CICheck(name: "a", state: .failure), CICheck(name: "b", state: .success)]))
                == "Failed: 1 of 2 failed")
        #expect(
            CIText.summary(CIStatus(checks: [CICheck(name: "a", state: .running), CICheck(name: "b", state: .success)]))
                == "Running: 1 of 2 passed, 1 in progress")
        #expect(CIText.summary(CIStatus(checks: [CICheck(name: "a", state: .success)])) == "Passed: 1 check")
    }

    private func findPanel(in view: NSView?) -> PullRequestsPanelView? {
        guard let view else { return nil }
        if let panel = view as? PullRequestsPanelView { return panel }
        for subview in view.subviews {
            if let panel = findPanel(in: subview) { return panel }
        }
        return nil
    }
}

@MainActor
@Suite struct PullRequestCreateButtonTests {
    @Test func disabledWithReasonWhenBranchHasOpenPullRequest() async {
        let model = makeModel(Repository(root: RepositoryRoot(path: "/r"), git: PanelGit()))
        await model.load()
        // У ветки `feature` в фейке уже есть PR #4.
        let state = CreateButtonState(model: model)
        #expect(!state.isEnabled)
        #expect(state.help == "PR #4 is already open for feature")
    }

    @Test func enabledWithHostingTitleBeforeLoad() {
        let model = makeModel(Repository(root: RepositoryRoot(path: "/r"), git: PanelGit()))
        let state = CreateButtonState(model: model)
        #expect(state.isEnabled)
        #expect(state.help == "Create Pull Request…")
    }

    @Test func rendersWithAndWithoutCreateAction() async {
        let model = makeModel(Repository(root: RepositoryRoot(path: "/r"), git: PanelGit()))
        await model.load()
        for action in [nil, { @MainActor () -> Void in }] as [(@MainActor () -> Void)?] {
            let view = NSHostingView(rootView: PullRequestsView(model: model, openDiff: { _ in }, createPullRequest: action))
            view.frame = NSRect(x: 0, y: 0, width: 360, height: 600)
            view.layoutSubtreeIfNeeded()
            #expect(view.fittingSize.width > 0)
        }
    }
}
