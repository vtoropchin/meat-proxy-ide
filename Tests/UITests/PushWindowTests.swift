import AppKit
import Core
import SwiftUI
import Testing
@testable import UI

private actor PushWindowGitState {
    var branch = BranchStatus(head: ObjectID("c2"), name: "main", upstream: "origin/main", ahead: 2, behind: 0)
    var remotes = [Remote(name: "origin", fetchURL: "u", pushURL: "u")]
    var pushes: [PushOptions] = []
    var pushError: GitError?
    var entries = [StatusEntry(path: "src/a.txt", workTree: .modified)]
    var commits = 0

    func set(branch: BranchStatus) { self.branch = branch }
    func set(remotes: [Remote]) { self.remotes = remotes }
    func set(pushError: GitError?) { self.pushError = pushError }

    func push(_ options: PushOptions) throws {
        if let pushError { throw pushError }
        pushes.append(options)
    }

    func commit(_ changes: CommitChangeSet) -> ObjectID {
        commits += 1
        let done = Set(changes.paths)
        entries.removeAll { done.contains($0.path) }
        return ObjectID("n\(commits)")
    }
}

private struct PushWindowGit: GitClient {
    let state = PushWindowGitState()

    private func commit(_ id: String, _ parent: String, _ subject: String) -> Commit {
        let who = Signature(name: "Ann", email: "ann@x", timestamp: 1_700_000_000)
        return Commit(id: ObjectID(id), parents: [ObjectID(parent)], author: who, committer: who, subject: subject)
    }

    func status() async throws -> WorkingTreeStatus { WorkingTreeStatus(branch: await state.branch, entries: await state.entries) }
    func inProgressOperation() async throws -> InProgressOperation { .none }
    func diff(_ target: DiffTarget, paths: [RepoPath], contextLines: Int) async throws -> [FileDiff] {
        [
            FileDiff(oldPath: "a.txt", newPath: "a.txt", change: .modified),
            FileDiff(oldPath: "b.txt", newPath: "b.txt", change: .modified),
        ]
    }
    func content(of path: RepoPath, at version: FileVersion) async throws -> [UInt8] { [] }
    func log(_ query: LogQuery) async throws -> [Commit] {
        guard case .revisions(let revisions) = query.revisions, revisions == ["origin/main..HEAD"] else { return [] }
        return [commit("c2", "c1", "second"), commit("c1", "c0", "first")]
    }
    func refs() async throws -> [Ref] {
        [Ref(fullName: "refs/remotes/origin/main", kind: .remoteBranch, target: ObjectID("c0"))]
    }
    func remotes() async throws -> [Remote] { await state.remotes }
    func stage(_ paths: [RepoPath]) async throws {}
    func unstage(_ paths: [RepoPath]) async throws {}
    func applyToIndex(_ patch: IndexPatch) async throws {}
    func discardWorkingTreeChanges(_ paths: [RepoPath]) async throws {}
    func commit(message: String, options: CommitOptions) async throws -> ObjectID { ObjectID("0") }
    func commit(_ changes: CommitChangeSet, message: String, options: CommitOptions) async throws -> ObjectID {
        await state.commit(changes)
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
private final class NoLayoutStore: WindowLayoutStore {
    func loadLayout(for project: ProjectLocation) -> WindowLayout? { nil }
    func saveLayout(_ layout: WindowLayout, for project: ProjectLocation) {}
}

@MainActor
@Suite(.serialized) struct PushWindowTests {
    /// Ждёт условие (задачи идут через акторы git, одних `yield` мало); без условия — короткая пауза.
    private func settle(until condition: (() -> Bool)? = nil) async {
        guard let condition else {
            try? await Task.sleep(for: .milliseconds(60))
            return
        }
        for _ in 0..<600 where !condition() { try? await Task.sleep(for: .milliseconds(5)) }
        for _ in 0..<5 { await Task.yield() }
    }

    private func makeWindow(_ git: PushWindowGit, name: String = "pushdemo") async -> MainWindowController {
        let environment = ProjectWindowEnvironment(
            panels: PanelRegistry.standard.registering([.commitPanel]),
            layoutStore: NoLayoutStore()
        ) { project in Repository(root: RepositoryRoot(path: project.path), git: git) }
        let controller = MainWindowController(project: ProjectLocation(path: "/tmp/\(name)"), environment: environment)
        controller.window?.setFrameAutosaveName("")
        await controller.context.repository?.refresh()
        return controller
    }

    private func pushController(_ window: MainWindowController) -> PushWindowController? {
        PushWindows.controller(for: window.context)
    }

    // MARK: Точки входа (C1)

    @Test func pushShortcutCommandOpensTheWindowForTheProject() async throws {
        let git = PushWindowGit()
        let window = await makeWindow(git)
        defer { window.close() }
        let controller = CommandController(
            registry: CommandRegistry.standard.registering(Command.branchSyncCommands), keymap: .jetBrainsMacOS
        ) { CommandContext(windows: nil, projectWindow: window) }
        _ = controller.makeMainMenu(appName: "App")
        #expect(controller.perform(.push))
        await settle { pushController(window) != nil }
        let push = try #require(pushController(window))
        #expect(push.window?.title == "Push Commits to pushdemo")
        #expect(push.window?.isVisible == true)
        // Окно отдельное: не лист и не модальное.
        #expect(window.window?.attachedSheet == nil && NSApp.modalWindow == nil)
        await settle { push.model.commits.count == 2 }
        #expect(push.model.commits.map(\.subject) == ["second", "first"])
        #expect(await git.state.pushes.isEmpty, "⇧⌘K не пушит сразу")

        // Повторный вызов поднимает то же окно.
        #expect(controller.perform(.push))
        await settle()
        #expect(pushController(window) === push)
        push.close()
    }

    @Test func branchesPopoverPushActionOpensTheWindow() async throws {
        let window = await makeWindow(PushWindowGit(), name: "pushpopover")
        defer { window.close() }
        let branches = try #require(window.context.branches)
        await BranchesPopoverAction.push.run(on: branches)
        let push = try #require(pushController(window))
        #expect(push.window?.isVisible == true)
        #expect(BranchesPopoverAction.push.closesPopover)
        push.close()
    }

    @Test func commitAndPushCommitsThenOpensTheWindow() async throws {
        let git = PushWindowGit()
        let window = await makeWindow(git, name: "pushcommit")
        defer { window.close() }
        window.showCommitPanel(nil)
        await settle { CommitPanels.panel(for: window.context) != nil }
        let panel = try #require(CommitPanels.panel(for: window.context))
        panel.workflow.message = "Ship it"
        #expect(panel.workflow.canCommit)
        panel.performCommit(push: true)
        await settle { pushController(window) != nil }
        let push = try #require(pushController(window))
        #expect(await git.state.commits == 1)
        #expect(await git.state.pushes.isEmpty, "push — только по кнопке окна")
        #expect(panel.workflow.outcome == .committedForPush(ObjectID("n1")))
        push.close()
    }

    @Test func plainCommitDoesNotOpenTheWindow() async throws {
        let git = PushWindowGit()
        let window = await makeWindow(git, name: "plaincommit")
        defer { window.close() }
        window.showCommitPanel(nil)
        await settle { CommitPanels.panel(for: window.context) != nil }
        let panel = try #require(CommitPanels.panel(for: window.context))
        panel.workflow.message = "Local"
        panel.performCommit(push: false)
        await settle { panel.workflow.outcome != nil }
        #expect(panel.workflow.outcome == .committed(ObjectID("n1")))
        await settle()
        #expect(pushController(window) == nil)
    }

    @Test func detachedHeadAndNoRemotesOpenNoWindow() async throws {
        let git = PushWindowGit()
        let window = await makeWindow(git, name: "pushnowindow")
        defer { window.close() }
        let branches = try #require(window.context.branches)
        await git.state.set(remotes: [])
        #expect(await branches.push() == false)
        #expect(branches.failure?.explanation.contains("no remotes") == true)
        await git.state.set(branch: BranchStatus(head: ObjectID("c2")))
        await window.context.repository?.refresh()
        #expect(await branches.push() == false)
        #expect(branches.failure?.explanation.contains("detached") == true)
        #expect(pushController(window) == nil)
    }

    // MARK: Окно

    @Test func windowClosesWithTheProjectWindowAndOnEscape() async throws {
        let window = await makeWindow(PushWindowGit(), name: "pushclose")
        PushWindows.show(in: window.context, projectWindow: window.window)
        let push = try #require(pushController(window))
        let pushWindow = try #require(push.window)
        #expect(pushWindow.styleMask.contains(.closable) && pushWindow.styleMask.contains(.resizable))
        pushWindow.cancelOperation(nil)
        #expect(!pushWindow.isVisible && pushController(window) == nil, "Esc закрывает окно")

        PushWindows.show(in: window.context, projectWindow: window.window)
        let again = try #require(pushController(window)?.window)
        window.close()
        #expect(!again.isVisible && pushController(window) == nil, "закрытие окна проекта закрывает Push")
    }

    @Test func successfulPushClosesTheWindowAndPostsTheNotice() async throws {
        let git = PushWindowGit()
        let window = await makeWindow(git, name: "pushok")
        defer { window.close() }
        PushWindows.show(in: window.context, projectWindow: window.window)
        let push = try #require(pushController(window))
        await settle { push.model.canPush }
        await push.model.push()
        #expect(await git.state.pushes == [PushOptions(remote: "origin", refspec: "refs/heads/main:refs/heads/main")])
        #expect(pushController(window) == nil && push.window?.isVisible == false)
        #expect(window.context.branches?.notice == "Pushed 2 commits to origin/main")
    }

    @Test func rejectedPushKeepsTheWindowOpenWithTheError() async throws {
        let git = PushWindowGit()
        await git.state.set(pushError: GitError(kind: .pushRejected, arguments: ["push"], exitCode: 1, message: "! [rejected]"))
        let window = await makeWindow(git, name: "pushreject")
        defer { window.close() }
        PushWindows.show(in: window.context, projectWindow: window.window)
        let push = try #require(pushController(window))
        await settle { push.model.canPush }
        await push.model.push()
        #expect(push.model.failure?.kind == .pushRejected)
        #expect(push.window?.isVisible == true && pushController(window) === push)
        push.close()
    }

    @Test func fileOpensTheMainWindowDiffTabThatStepsThroughTheFiles() async throws {
        let window = await makeWindow(PushWindowGit(), name: "pushdiff")
        defer { window.close() }
        let context = window.context
        PushWindows.show(in: context, projectWindow: window.window)
        let push = try #require(pushController(window))
        await settle { push.model.files.files != nil }
        var broughtToFront = 0
        context.bringWindowToFront = { broughtToFront += 1 }
        push.openDiff("a.txt")
        let tab = try #require(context.editor.diff)
        #expect(tab.source(in: nil) == .range(base: ObjectID("c0"), head: ObjectID("c2"), "a.txt", oldPath: nil))
        #expect(tab.title == "a.txt @ 2 commits")
        #expect(context.editor.selectedTab == .diff && context.editor.diffFocusRequests == 1 && broughtToFront == 1)
        #expect(push.window?.isVisible == true, "окно Push остаётся открытым")
        let navigation = try #require(context.diffNavigation(for: tab))
        #expect(navigation.neighborName(.backward) == nil && navigation.neighborName(.forward) == "b.txt")
        navigation.open(.forward)
        #expect(context.editor.diff?.path == "b.txt" && push.model.files.selectedFile == "b.txt")

        // Выбран другой набор коммитов: соседей у прежней вкладки нет.
        push.model.select(.commit(ObjectID("c1")))
        #expect(navigation.neighborName(.forward) == nil && context.diffNavigation(for: tab) == nil)
        push.close()
        #expect(context.editor.diff?.path == "b.txt", "вкладка переживает окно Push")
        #expect(context.diffNavigations[.push] == nil)
    }

    // MARK: Force Push и кнопки (C4)

    @Test func forcePushAlertAsksBeforeOverwriting() {
        let alert = PushWindowController.makeForcePushAlert(destination: "origin/feature")
        #expect(alert.messageText == "Force push to origin/feature?")
        #expect(alert.buttons.map(\.title) == ["Force Push", "Cancel"])
        #expect(alert.buttons.first?.hasDestructiveAction == true)
        #expect(alert.informativeText.contains("--force-with-lease"))
    }

    @Test func pushAndForcePushAreSeparateButtons() {
        let buttons = PushButtonsView()
        #expect(buttons.pushButton.keyEquivalent == "\r" && buttons.pushButton.title == "Push")
        #expect(buttons.forceButton.title == "Force Push…" && buttons.forceButton.keyEquivalent.isEmpty)
        #expect(buttons.arrangedSubviews == [buttons.forceButton, buttons.pushButton])
        #expect(!buttons.pushButton.isEnabled && !buttons.forceButton.isEnabled)
        buttons.canPush = true
        buttons.canForcePush = true
        var forced = 0
        var pushed = 0
        buttons.onForcePush = { forced += 1 }
        buttons.onPush = { pushed += 1 }
        #expect(buttons.pushButton.isEnabled && buttons.forceButton.isEnabled && buttons.forceButton.toolTip == nil)
        _ = buttons.forceButton.target?.perform(buttons.forceButton.action)
        _ = buttons.pushButton.target?.perform(buttons.pushButton.action)
        #expect(forced == 1 && pushed == 1)
    }

    @Test func forcePushAsksForConfirmationAndPushDoesNot() async throws {
        let git = PushWindowGit()
        let window = await makeWindow(git, name: "pushconfirm")
        defer { window.close() }
        window.context.pushSettings.protectedBranchesText = ""
        PushWindows.show(in: window.context, projectWindow: window.window)
        let push = try #require(pushController(window))
        await settle { push.model.canForcePush }
        #expect(push.model.canForcePush)
        push.askForcePush()
        let sheet = try #require(push.window?.attachedSheet, "Force Push… показывает подтверждение")
        #expect(await git.state.pushes.isEmpty, "без ответа на подтверждение push не идёт")
        push.window?.endSheet(sheet, returnCode: .alertSecondButtonReturn)
        #expect(await git.state.pushes.isEmpty)
        push.close()
    }

    @Test func returnInAFileListDoesNotPressPush() {
        let button = PushButtonsView()
        button.canPush = true
        let table = NSTableView(frame: NSRect(x: 0, y: 50, width: 300, height: 150))
        table.addTableColumn(NSTableColumn(identifier: NSUserInterfaceItemIdentifier("c")))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 200), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let content = NSView(frame: window.contentRect(forFrameRect: window.frame))
        content.addSubview(button)
        content.addSubview(table)
        window.contentView = content
        let event = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
            context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36)!
        window.makeKeyAndOrderFront(nil)
        #expect(window.makeFirstResponder(table))
        #expect(window.firstResponder === table)
        #expect(button.pushButton.window === window)
        #expect(!button.pushButton.performKeyEquivalent(with: event))
        window.close()
    }

    @Test func forcePushIsDisabledWithTooltipForProtectedBranch() {
        let buttons = PushButtonsView()
        buttons.canPush = true
        buttons.canForcePush = false
        buttons.forceBlockedReason = "Force push to main is prohibited"
        #expect(!buttons.forceButton.isEnabled && buttons.forceButton.toolTip == "Force push to main is prohibited")
        #expect(buttons.pushButton.isEnabled)
    }

    @Test func dialogViewRendersInEveryState() async throws {
        let window = await makeWindow(PushWindowGit(), name: "pushrender")
        defer { window.close() }
        PushWindows.show(in: window.context, projectWindow: window.window)
        let push = try #require(pushController(window))
        await settle { push.model.files.files != nil }
        let view = try #require(push.window?.contentView)
        view.frame = NSRect(x: 0, y: 0, width: 1000, height: 640)
        view.layoutSubtreeIfNeeded()
        #expect(view.fittingSize.width > 0)
        push.model.select(.commit(ObjectID("c1")))
        view.layoutSubtreeIfNeeded()
        #expect(view.descendants(of: PushButtonsView.self).count == 1)
        push.close()
    }
}

private extension NSView {
    func descendants<T: NSView>(of type: T.Type) -> [T] {
        subviews.flatMap { ($0 as? T).map { [$0] } ?? [] } + subviews.flatMap { $0.descendants(of: type) }
    }
}
