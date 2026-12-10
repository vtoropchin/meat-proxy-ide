import AppKit
import Core
import Testing
@testable import UI

private actor PanelGitState {
    var entries: [StatusEntry] = [
        StatusEntry(path: "src/a.txt", workTree: .modified),
        StatusEntry(path: "src/b.txt", workTree: .modified),
        StatusEntry(path: "notes.txt", kind: .untracked),
    ]
    var commits: [(CommitChangeSet, String, CommitOptions)] = []
    var pushes: [PushOptions] = []

    func commit(_ changes: CommitChangeSet, _ message: String, _ options: CommitOptions) -> ObjectID {
        commits.append((changes, message, options))
        let done = Set(changes.paths)
        entries.removeAll { done.contains($0.path) }
        return ObjectID("c\(commits.count)")
    }

    func push(_ options: PushOptions) { pushes.append(options) }
}

/// git для панели: status из списка, коммит набора убирает файлы из status.
private struct PanelGit: GitClient {
    let state = PanelGitState()

    func status() async throws -> WorkingTreeStatus {
        WorkingTreeStatus(
            branch: BranchStatus(head: ObjectID("h\(await state.commits.count)"), name: "main", upstream: "origin/main"),
            entries: await state.entries)
    }
    func inProgressOperation() async throws -> InProgressOperation { .none }
    func diff(_ target: DiffTarget, paths: [RepoPath], contextLines: Int) async throws -> [FileDiff] { [] }
    func content(of path: RepoPath, at version: FileVersion) async throws -> [UInt8] { [] }
    func log(_ query: LogQuery) async throws -> [Commit] { [] }
    func refs() async throws -> [Ref] { [] }
    func remotes() async throws -> [Remote] { [Remote(name: "origin", fetchURL: "u", pushURL: "u")] }
    func stage(_ paths: [RepoPath]) async throws {}
    func unstage(_ paths: [RepoPath]) async throws {}
    func applyToIndex(_ patch: IndexPatch) async throws {}
    func discardWorkingTreeChanges(_ paths: [RepoPath]) async throws {}
    func commit(message: String, options: CommitOptions) async throws -> ObjectID { ObjectID("0") }
    func commit(_ changes: CommitChangeSet, message: String, options: CommitOptions) async throws -> ObjectID {
        await state.commit(changes, message, options)
    }
    func fetch(_ options: FetchOptions) async throws {}
    func pull(_ options: PullOptions) async throws {}
    func push(_ options: PushOptions) async throws { await state.push(options) }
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
@Suite(.serialized) struct CommitPanelTests {
    /// Дать отработать отложенным обновлениям вью (наблюдение за моделью — через Task).
    private func settle() async {
        for _ in 0..<20 { await Task.yield() }
    }

    private func makePanel() async -> (PanelGit, CommitPanelView, NSWindow) {
        let git = PanelGit()
        let repository = Repository(root: RepositoryRoot(path: "/tmp/commit-panel"), git: git)
        await repository.refresh()
        let panel = CommitPanelView(
            workflow: CommitWorkflow(repository: repository, historyStore: InMemoryCommitMessageHistoryStore()))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 360, height: 640), styleMask: [.titled], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = panel
        panel.layoutSubtreeIfNeeded()
        return (git, panel, window)
    }

    private func outline(_ panel: CommitPanelView) -> NSOutlineView {
        panel.descendants(of: ChangeOutlineView.self).first!
    }

    private func titles(_ outline: NSOutlineView) -> [String] {
        (0..<outline.numberOfRows).compactMap { (outline.item(atRow: $0) as? ChangeTreeItem)?.node.title }
    }

    @Test func showsExpandedTreeWithDefaultSelection() async {
        let (_, panel, _) = await makePanel()
        let outline = outline(panel)
        #expect(titles(outline) == ["Changes", "src", "a.txt", "b.txt", "Unversioned Files", "notes.txt"])
        let states = (0..<outline.numberOfRows).compactMap {
            (outline.view(atColumn: 0, row: $0, makeIfNecessary: true) as? ChangeTreeCellView)?.checkbox.state
        }
        #expect(states == [.on, .on, .on, .on, .off, .off])
    }

    @Test func checkboxAndSpaceToggleInclusion() async {
        let (_, panel, window) = await makePanel()
        let outline = outline(panel)
        let cell = outline.view(atColumn: 0, row: 2, makeIfNecessary: true) as! ChangeTreeCellView
        cell.checkbox.performClick(nil)
        #expect(panel.workflow.inclusion.included == ["src/b.txt"])
        await settle()
        let group = outline.view(atColumn: 0, row: 0, makeIfNecessary: true) as! ChangeTreeCellView
        #expect(group.checkbox.state == .mixed)

        outline.selectRowIndexes(IndexSet(integer: 5), byExtendingSelection: false)
        window.makeFirstResponder(outline)
        outline.keyDown(with: NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
            context: nil, characters: " ", charactersIgnoringModifiers: " ", isARepeat: false, keyCode: 49)!)
        #expect(panel.workflow.inclusion.included == ["src/b.txt", "notes.txt"])
    }

    @Test func messageEnablesCommitAndCommitAndPushRuns() async {
        let (git, panel, _) = await makePanel()
        let commitButton = panel.descendants(of: NSButton.self).first { $0.title == "Commit" }!
        #expect(!commitButton.isEnabled)
        let text = panel.descendants(of: CommitMessageTextView.self).first!
        text.string = "Message"
        text.didChangeText()
        await settle()
        #expect(panel.workflow.message == "Message")
        #expect(commitButton.isEnabled)

        panel.performCommit(push: true)
        for _ in 0..<50 where await git.state.pushes.isEmpty { await settle() }
        let commits = await git.state.commits
        #expect(commits.map(\.0.paths) == [["src/a.txt", "src/b.txt"]])
        #expect(await git.state.pushes == [PushOptions()])
        await settle()
        #expect(text.string.isEmpty)
        #expect(titles(outline(panel)) == ["Unversioned Files", "notes.txt"])
    }

    @Test func commitCommandOpensPanelAndFocusesMessage() async {
        let environment = ProjectWindowEnvironment(
            panels: PanelRegistry.standard.registering([.commitPanel(historyStore: InMemoryCommitMessageHistoryStore())]),
            layoutStore: NoLayoutStore()
        ) { project in
            Repository(root: RepositoryRoot(path: project.path), git: PanelGit())
        }
        let controller = MainWindowController(project: ProjectLocation(path: "/tmp/commit-command"), environment: environment)
        controller.window?.setFrameAutosaveName("")
        controller.context.layout.showPanel(.project)
        controller.showCommitPanel(nil)
        await settle()
        controller.window?.layoutIfNeeded()
        #expect(controller.context.layout.isShowing(.commit))
        #expect(controller.window?.firstResponder is CommitMessageTextView)
        controller.close()
    }

    @Test func menuItemsUseJetBrainsShortcuts() {
        let menu = NSMenu()
        CommitCommands.installMenuItems(in: menu)
        let git = menu.item(withTitle: "Git")?.submenu
        let commit = git?.item(withTitle: "Commit…")
        let push = git?.item(withTitle: "Commit and Push…")
        #expect(commit?.keyEquivalent == "k" && commit?.keyEquivalentModifierMask == .command)
        #expect(push?.keyEquivalent == "k" && push?.keyEquivalentModifierMask == [.command, .option])
    }
}

extension NSView {
    fileprivate func descendants<T: NSView>(of type: T.Type) -> [T] {
        subviews.flatMap { (($0 as? T).map { [$0] } ?? []) + $0.descendants(of: type) }
    }
}
