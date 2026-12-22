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
        ["src/a.txt", "src/b.txt", "z.txt"].map { FileDiff(oldPath: RepoPath($0), newPath: RepoPath($0), change: .modified) }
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
private func makeModel(
    _ repository: Repository, _ mode: CommitFileListViewModeModel? = nil
) -> PullRequestListModel {
    let connection = HostingConnection(
        target: HostingTarget(kind: .github, host: "github.com", projectPath: "octo/app"),
        token: HostingToken(value: "tok_SECRET", source: .githubCLI))
    // Автообновление в тестах не ждёт реального времени, но и не крутится вхолостую.
    return PullRequestListModel(
        repository: repository, connect: { _ in connection }, listing: PanelHosting(), accounts: PanelHosting(),
        fileListMode: mode, sleep: { _ in try await Task.sleep(for: .seconds(3600)) })
}

private let changedFiles = ["src/a.txt", "src/b.txt", "z.txt"].map { CommitFile(path: RepoPath($0), change: .modified) }

private func prTab(_ path: RepoPath) -> CommitDiffTab {
    CommitDiffTab(
        commit: ObjectID(headSHA), path: path,
        pullRequest: PullRequestDiffOrigin(number: 4, kind: .github, base: ObjectID(baseSHA)))
}

/// Окно проекта с открытой панелью Pull Requests и выбранным PR #4.
@MainActor
private func makeWindow() async throws -> (MainWindowController, PullRequestsPanelView) {
    let environment = ProjectWindowEnvironment(
        panels: PanelRegistry.standard.registering([.pullRequestsPanel { makeModel($0, $1) }]),
        layoutStore: NoStore()
    ) { project in
        Repository(root: RepositoryRoot(path: project.path), git: PanelGit())
    }
    let controller = MainWindowController(project: ProjectLocation(path: "/tmp/pr-diff"), environment: environment)
    controller.window?.setFrameAutosaveName("")
    controller.context.layout.showPanel(.pullRequests)
    await waitUntil { findPanel(in: controller.window?.contentView) != nil }
    let panel = try #require(findPanel(in: controller.window?.contentView))
    await waitUntil { panel.model.phase == .ready }
    await panel.model.select(4)
    return (controller, panel)
}

@MainActor
private func findPanel(in view: NSView?) -> PullRequestsPanelView? {
    guard let view else { return nil }
    if let panel = view as? PullRequestsPanelView { return panel }
    for subview in view.subviews {
        if let panel = findPanel(in: subview) { return panel }
    }
    return nil
}

/// Таблица списка файлов (SwiftUI `List`); вторая таблица панели — список PR.
@MainActor
private func fileList(in panel: PullRequestsPanelView, rows: Int) async throws -> NSTableView {
    func tables(_ view: NSView) -> [NSTableView] {
        (view as? NSTableView).map { [$0] } ?? view.subviews.flatMap(tables)
    }
    for _ in 0..<300 {
        panel.window?.contentView?.layoutSubtreeIfNeeded()
        if let list = tables(panel).first(where: { $0.numberOfRows == rows }) { return list }
        try await Task.sleep(for: .milliseconds(10))
    }
    Issue.record("список файлов не построен")
    throw CancellationError()
}

private func pause() async throws {
    for _ in 0..<10 { try await Task.sleep(for: .milliseconds(10)) }
}

@MainActor
private func pressKey(_ characters: String, keyCode: UInt16, flags: NSEvent.ModifierFlags = [], in window: NSWindow) async throws {
    let event = try #require(NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: window.windowNumber,
        context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false,
        keyCode: keyCode))
    window.sendEvent(event)
    try await pause()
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
            panels: PanelRegistry.standard.registering([.pullRequestsPanel { makeModel($0, $1) }]),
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
        #expect(panel.model.files == .loaded)
        #expect(panel.model.fileList.files == changedFiles)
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
        #expect(model.diffTab(for: "z.txt")?.source == .range(base: ObjectID(baseSHA), head: ObjectID(headSHA), "z.txt"))
    }

    @Test func openingFileShowsRangeDiffInTheSharedPreviewTab() async throws {
        let (controller, panel) = try await makeWindow()
        defer { controller.close() }
        let context = controller.context
        #expect(panel.model.fileList.mode === context.commitFileListMode, "режим списка общий с Git log")
        context.openCommitDiff(ObjectID("abc"), "log.txt")

        panel.openDiff(path: "src/a.txt")
        #expect(context.editor.commitDiff == prTab("src/a.txt"))
        #expect(context.editor.commitDiff?.source
            == .range(base: ObjectID(baseSHA), head: ObjectID(headSHA), "src/a.txt"))
        #expect(context.editor.commitDiff?.title == "a.txt @ #4")
        #expect(context.editor.commitDiff?.toolTip == "src/a.txt\nPR #4")
        #expect(context.editor.tabs == [.commitDiff], "вкладка коммита заменена, второй нет")
        #expect(context.editor.selectedTab == .commitDiff)

        panel.openDiff(path: "z.txt")
        #expect(context.editor.commitDiff == prTab("z.txt"))
        #expect(context.editor.tabs == [.commitDiff])

        // Другой PR (снятый выбор) вкладку не закрывает и соседей ей не даёт.
        await panel.model.select(nil)
        #expect(context.editor.commitDiff == prTab("z.txt"))
        #expect(context.diffNavigation(for: prTab("z.txt")) == nil)
    }

    @Test func neighborsComeFromTheListTheTabWasOpenedFrom() async throws {
        let (controller, panel) = try await makeWindow()
        defer { controller.close() }
        let context = controller.context
        var logRequests: [RepoPath] = []
        context.commitDiffNavigation = { _, path in
            logRequests.append(path)
            return nil
        }
        panel.openDiff(path: "src/a.txt")
        let navigation = try #require(context.diffNavigation(for: prTab("src/a.txt")))
        #expect(logRequests.isEmpty, "вкладка PR не спрашивает лог")
        #expect(navigation.neighborName(.forward) == "b.txt")
        #expect(navigation.neighborID(.forward) == "src/b.txt")
        #expect(navigation.neighborName(.backward) == nil)

        navigation.open(.forward)
        #expect(panel.model.fileList.selectedFile == "src/b.txt", "выделение списка следует за вкладкой")
        #expect(context.editor.commitDiff == prTab("src/b.txt"))

        // Свёрнутый каталог и плоский режим меняют соседей открытой вкладки.
        let last = try #require(context.diffNavigation(for: prTab("z.txt")))
        #expect(last.neighborName(.backward) == "b.txt")
        panel.model.fileList.setDirectory("src", expanded: false)
        #expect(last.neighborName(.backward) == nil)
        context.commitFileListMode.toggle()
        #expect(last.neighborName(.backward) == "b.txt")

        #expect(context.diffNavigation(for: CommitDiffTab(commit: ObjectID(headSHA), path: "z.txt")) == nil)
        #expect(logRequests == ["z.txt"], "вкладка коммита спрашивает лог")
    }

    @Test func clickAndArrowsInTheFileListOpenDiffsAndKeepFocus() async throws {
        let (controller, panel) = try await makeWindow()
        defer { controller.close() }
        let context = controller.context
        let window = try #require(controller.window)
        // src/, a.txt, b.txt, z.txt
        let list = try await fileList(in: panel, rows: 4)
        let hosting = try #require(panel.subviews.first)
        let recognizer = try #require(hosting.gestureRecognizers.compactMap { $0 as? FileListFocusRecognizer }.first)
        let event = try #require(NSEvent.mouseEvent(
            with: .leftMouseDown, location: list.convert(NSPoint(x: 40, y: list.rect(ofRow: 0).midY), to: nil),
            modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0,
            clickCount: 1, pressure: 1))
        recognizer.mouseDown(with: event)
        #expect(window.firstResponder === list, "щелчок по файлу отдаёт фокус списку файлов")

        list.selectRowIndexes([0], byExtendingSelection: false)
        try await pause()
        #expect(panel.model.fileList.selectedRow == .directory("src"))
        #expect(context.editor.commitDiff == nil, "каталог дифф не открывает")

        let down = "\u{F701}"
        try await pressKey(down, keyCode: 125, flags: [.numericPad, .function], in: window)
        #expect(context.editor.commitDiff == prTab("src/a.txt"))
        #expect(window.firstResponder === list, "фокус остаётся в списке")

        context.editor.closeCommitDiff()
        try await pressKey("\r", keyCode: 36, in: window)
        #expect(context.editor.commitDiff == prTab("src/a.txt"), "Enter открывает закрытую вкладку снова")

        // Обновление списка с теми же OID: выделение и вкладка на месте.
        await panel.model.load()
        #expect(panel.model.fileList.selectedFile == "src/a.txt")
        #expect(context.editor.commitDiff == prTab("src/a.txt"))
        _ = try await fileList(in: panel, rows: 4)
        try await pressKey(down, keyCode: 125, flags: [.numericPad, .function], in: window)
        #expect(context.editor.commitDiff == prTab("src/b.txt"))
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
