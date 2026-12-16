import AppKit
import Core
import Synchronization
import Testing
@testable import UI

// MARK: - Фейки

private actor MemoryDirectories: DirectoryListing {
    var directories: [String: [DirectoryEntry]] = [:]
    func set(_ path: String, _ entries: [DirectoryEntry]) { directories[path] = entries }
    func entries(atPath path: String) async throws -> [DirectoryEntry] { directories[path] ?? [] }
}

private struct FixedIgnore: IgnoreChecking, MetadataLayoutReading {
    var ignored: Set<RepoPath> = []
    func ignoredPaths(_ paths: [RepoPath]) async throws -> Set<RepoPath> { Set(paths.filter(ignored.contains)) }
    func metadataLayout() async throws -> MetadataLayout { MetadataLayout(directories: ["/r/.git"]) }
}

/// Наблюдение, которым тест управляет вручную.
private final class ManualWatching: FileSystemWatching, Sendable {
    private let continuation = Mutex<AsyncStream<[FileSystemEvent]>.Continuation?>(nil)
    private let started = Mutex(0)
    var startCount: Int { started.withLock { $0 } }

    func events(under paths: [String]) -> AsyncStream<[FileSystemEvent]> {
        let (stream, continuation) = AsyncStream.makeStream(of: [FileSystemEvent].self)
        self.continuation.withLock { $0 = continuation }
        started.withLock { $0 += 1 }
        return stream
    }

    func send(_ events: [FileSystemEvent]) {
        _ = continuation.withLock { $0?.yield(events) }
    }
}

/// git со статусом, который задаёт тест.
private final class StatusGit: GitClient, Sendable {
    private let entries = Mutex<[StatusEntry]>([])
    private let calls = Mutex<(unstaged: [RepoPath], discarded: [RepoPath])>(([], []))
    func set(_ entries: [StatusEntry]) { self.entries.withLock { $0 = entries } }
    var unstaged: [RepoPath] { calls.withLock { $0.unstaged } }
    var discarded: [RepoPath] { calls.withLock { $0.discarded } }

    func status() async throws -> WorkingTreeStatus {
        WorkingTreeStatus(branch: BranchStatus(name: "main"), entries: entries.withLock { $0 })
    }
    func inProgressOperation() async throws -> InProgressOperation { .none }
    func diff(_ target: DiffTarget, paths: [RepoPath], contextLines: Int) async throws -> [FileDiff] { [] }
    func content(of path: RepoPath, at version: FileVersion) async throws -> [UInt8] { [] }
    func log(_ query: LogQuery) async throws -> [Commit] { [] }
    func refs() async throws -> [Ref] { [] }
    func remotes() async throws -> [Remote] { [] }
    func stage(_ paths: [RepoPath]) async throws {}
    func unstage(_ paths: [RepoPath]) async throws { calls.withLock { $0.unstaged += paths } }
    func applyToIndex(_ patch: IndexPatch) async throws {}
    func discardWorkingTreeChanges(_ paths: [RepoPath]) async throws { calls.withLock { $0.discarded += paths } }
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
}

@MainActor
private final class NoLayoutStore: WindowLayoutStore {
    func loadLayout(for project: ProjectLocation) -> WindowLayout? { nil }
    func saveLayout(_ layout: WindowLayout, for project: ProjectLocation) {}
}

private struct ManualFileWatching: FileWatchingFactory {
    let watching: ManualWatching

    @MainActor func makeOpenFilesMonitor(root: RepositoryRoot) -> OpenFilesMonitor {
        OpenFilesMonitor(root: root, reader: NoFiles())
    }

    @MainActor func makeWatcher(root: RepositoryRoot, repository: Repository?, openFiles: OpenFilesMonitor?) -> WorkspaceWatcher {
        WorkspaceWatcher(
            root: root, watching: watching, ignore: FixedIgnore(), layout: FixedIgnore(),
            repository: repository, openFiles: openFiles)
    }
}

private struct NoFiles: FileContentReading {
    func contents(atPath path: String) async throws -> [UInt8]? { nil }
}

private func file(_ name: String) -> DirectoryEntry { DirectoryEntry(name: name, isDirectory: false) }
private func dir(_ name: String) -> DirectoryEntry { DirectoryEntry(name: name, isDirectory: true) }

/// Дождаться условия, давая поработать задачам главного актора.
@MainActor
private func eventually(_ condition: () -> Bool) async {
    for _ in 0 ..< 400 where !condition() {
        try? await Task.sleep(for: .milliseconds(5))
    }
}

// MARK: - Дерево

@MainActor
@Suite(.serialized) struct ProjectTreeViewTests {
    private let disk = MemoryDirectories()
    private let git = StatusGit()

    private func makeView(
        ignored: Set<RepoPath> = [], watcher: WorkspaceWatcher? = nil, repository: Repository? = nil,
        webBrowsers: RecordingBrowsers? = nil
    ) -> (ProjectTreeView, ProjectContext) {
        let root = RepositoryRoot(path: "/r")
        let project = ProjectLocation(path: "/r")
        let repository = repository ?? Repository(root: root, git: git)
        let context = ProjectContext(
            project: project, repository: repository,
            layout: ProjectLayout(project: project, panels: PanelRegistry.standard.panelIDsByZone, store: NoLayoutStore()),
            watcher: watcher, webBrowsers: webBrowsers)
        let tree = ProjectTree(root: root, listing: disk, ignore: FixedIgnore(ignored: ignored))
        let view = ProjectTreeView(context: context, tree: tree)
        view.frame = NSRect(x: 0, y: 0, width: 300, height: 600)
        return (view, context)
    }

    private func rows(_ view: ProjectTreeView) -> [String] {
        (0 ..< view.outlineView.numberOfRows).compactMap { (view.outlineView.item(atRow: $0) as? ProjectTreeNode)?.name }
    }

    private func node(_ view: ProjectTreeView, _ name: String) -> ProjectTreeNode? {
        (0 ..< view.outlineView.numberOfRows)
            .compactMap { view.outlineView.item(atRow: $0) as? ProjectTreeNode }
            .first { $0.name == name }
    }

    private func color(_ view: ProjectTreeView, _ name: String) -> NSColor? {
        guard let item = node(view, name) else { return nil }
        let row = view.outlineView.row(forItem: item)
        let cell = view.outlineView.view(atColumn: 0, row: row, makeIfNecessary: true) as? ProjectTreeCellView
        return cell?.textField?.textColor
    }

    @Test func showsExpandedRootWithoutGitDirectory() async {
        await disk.set("/r", [dir(".git"), dir("src"), file("README.md")])
        let (view, _) = makeView()
        await eventually { view.outlineView.numberOfRows == 3 }
        #expect(rows(view) == ["r", "src", "README.md"])
    }

    @Test func expandingLoadsDirectoryLazily() async {
        await disk.set("/r", [dir("src")])
        await disk.set("/r/src", [file("main.swift")])
        let (view, _) = makeView()
        await eventually { view.outlineView.numberOfRows == 2 }
        let src = node(view, "src")!
        #expect(!src.isLoaded)
        view.outlineView.expandItem(src)
        await eventually { view.outlineView.numberOfRows == 3 }
        #expect(rows(view) == ["r", "src", "main.swift"])
    }

    private func event(keyCode: UInt16, modifiers: NSEvent.ModifierFlags = []) -> NSEvent {
        let characters = keyCode == 123 ? "\u{F702}" : "\u{F703}"
        return NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers.union([.numericPad, .function]), timestamp: 0,
            windowNumber: 0, context: nil, characters: characters, charactersIgnoringModifiers: characters,
            isARepeat: false, keyCode: keyCode)!
    }

    private func press(_ view: ProjectTreeView, keyCode: UInt16) {
        view.outlineView.keyDown(with: event(keyCode: keyCode))
    }

    private func selectedNames(_ view: ProjectTreeView) -> [String] {
        view.outlineView.selectedRowIndexes.compactMap { (view.outlineView.item(atRow: $0) as? ProjectTreeNode)?.name }
    }

    @Test func rightExpandsThenSelectsFirstChildLeftGoesBack() async {
        await disk.set("/r", [dir("src"), file("a.swift")])
        await disk.set("/r/src", [file("main.swift")])
        let (view, _) = makeView()
        await eventually { view.outlineView.numberOfRows == 3 }
        view.outlineView.selectRowIndexes(IndexSet(integer: view.outlineView.row(forItem: node(view, "src"))), byExtendingSelection: false)

        press(view, keyCode: 124)
        #expect(view.outlineView.isItemExpanded(node(view, "src")))
        #expect(selectedNames(view) == ["src"])
        // Раскрыт, но дети ещё читаются: ничего.
        press(view, keyCode: 124)
        #expect(selectedNames(view) == ["src"])

        await eventually { view.outlineView.numberOfRows == 4 }
        press(view, keyCode: 124)
        #expect(selectedNames(view) == ["main.swift"])
        // → на файле — следующая строка, в том числе выше по дереву; на последней — ничего.
        press(view, keyCode: 124)
        #expect(selectedNames(view) == ["a.swift"])
        press(view, keyCode: 124)
        #expect(selectedNames(view) == ["a.swift"])
        view.outlineView.selectRowIndexes(IndexSet(integer: view.outlineView.row(forItem: node(view, "main.swift"))), byExtendingSelection: false)

        press(view, keyCode: 123)
        #expect(selectedNames(view) == ["src"])
        press(view, keyCode: 123)
        #expect(!view.outlineView.isItemExpanded(node(view, "src")))
        #expect(selectedNames(view) == ["src"])
        press(view, keyCode: 123)
        #expect(selectedNames(view) == ["r"])
        press(view, keyCode: 123)
        #expect(!view.outlineView.isItemExpanded(node(view, "r")))
        press(view, keyCode: 123)
        #expect(selectedNames(view) == ["r"])
    }

    @Test func rightOnEmptyExpandedDirectoryMovesToNextRow() async {
        await disk.set("/r", [dir("empty"), file("a.swift")])
        let (view, _) = makeView()
        await eventually { view.outlineView.numberOfRows == 3 }
        let empty = node(view, "empty")!
        view.outlineView.expandItem(empty)
        await eventually { empty.isLoaded }
        view.outlineView.selectRowIndexes(IndexSet(integer: view.outlineView.row(forItem: empty)), byExtendingSelection: false)
        press(view, keyCode: 124)
        #expect(selectedNames(view) == ["a.swift"])
        #expect(view.outlineView.isItemExpanded(empty))
    }

    @Test func arrowRuleNeedsSingleSelectionAndNoModifiers() async {
        await disk.set("/r", [dir("src"), file("a.swift")])
        await disk.set("/r/src", [file("main.swift"), file("x.swift")])
        let (view, _) = makeView()
        await eventually { view.outlineView.numberOfRows == 3 }
        view.outlineView.expandItem(node(view, "src"))
        await eventually { view.outlineView.numberOfRows == 5 }
        let row = { view.outlineView.row(forItem: node(view, $0)) }

        view.outlineView.selectRowIndexes(IndexSet([row("main.swift"), row("x.swift")]), byExtendingSelection: false)
        press(view, keyCode: 123)
        #expect(selectedNames(view) == ["main.swift", "x.swift"])

        view.outlineView.selectRowIndexes(IndexSet(integer: row("main.swift")), byExtendingSelection: false)
        // С модификаторами клавиша остаётся `NSOutlineView`.
        for modifiers: NSEvent.ModifierFlags in [.command, .option, .shift, .control] {
            #expect(!view.outlineView.handleTreeArrow(event(keyCode: 123, modifiers: modifiers)))
            #expect(!view.outlineView.handleTreeArrow(event(keyCode: 124, modifiers: modifiers)))
        }
        #expect(selectedNames(view) == ["main.swift"])
    }

    @Test func namesAreColoredByStatus() async {
        await disk.set("/r", [dir("build"), file("a.swift"), file("b.swift"), file("c.swift")])
        git.set([
            StatusEntry(path: "a.swift", workTree: .modified),
            StatusEntry(path: "b.swift", kind: .untracked),
        ])
        let (view, context) = makeView(ignored: ["build/"])
        await context.repository?.refresh()
        await eventually { view.outlineView.numberOfRows == 5 }
        #expect(color(view, "a.swift") == .theme(.fileStatusModified))
        #expect(color(view, "b.swift") == .theme(.fileStatusUntracked))
        #expect(color(view, "c.swift") == .theme(.textPrimary))
        #expect(color(view, "build") == .theme(.fileStatusIgnored))
        // Корень проекта не окрашивается.
        #expect(color(view, "r") == .theme(.textPrimary))

        // Новый снимок статуса перекрашивает видимые строки.
        git.set([])
        await context.repository?.refresh()
        await eventually { color(view, "a.swift") == .theme(.textPrimary) }
        #expect(color(view, "a.swift") == .theme(.textPrimary))
    }

    @Test func revealExpandsAncestorsSelectsRowAndFocusesTree() async {
        await disk.set("/r", [dir("src"), file("a.swift")])
        await disk.set("/r/src", [dir("ui")])
        await disk.set("/r/src/ui", [file("View.swift")])
        let (view, _) = makeView()
        let window = NSWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = view
        await eventually { view.outlineView.numberOfRows == 3 }
        await view.reveal("src/ui/View.swift")
        #expect(rows(view) == ["r", "src", "ui", "View.swift", "a.swift"])
        let selected = view.outlineView.selectedRow
        #expect((view.outlineView.item(atRow: selected) as? ProjectTreeNode)?.path == "src/ui/View.swift")
        #expect(window.firstResponder === view.outlineView)
    }

    @Test func revealOfMissingFileSelectsNearestAncestor() async {
        await disk.set("/r", [dir("src")])
        await disk.set("/r/src", [file("a.swift")])
        let (view, _) = makeView()
        await eventually { view.outlineView.numberOfRows == 2 }
        await view.reveal("src/deleted.swift")
        let selected = view.outlineView.selectedRow
        #expect((view.outlineView.item(atRow: selected) as? ProjectTreeNode)?.path == "src")
    }

    @Test func requestBeforeTreeViewExistsIsPickedUpOnCreation() async {
        await disk.set("/r", [dir("src")])
        await disk.set("/r/src", [file("a.swift")])
        let root = RepositoryRoot(path: "/r")
        let project = ProjectLocation(path: "/r")
        let context = ProjectContext(
            project: project, repository: Repository(root: root, git: git),
            layout: ProjectLayout(project: project, panels: PanelRegistry.standard.panelIDsByZone, store: NoLayoutStore()))
        context.selectInProjectView("src/a.swift")
        #expect(context.pendingTreeReveal == "src/a.swift")
        let view = ProjectTreeView(context: context, tree: ProjectTree(root: root, listing: disk, ignore: FixedIgnore()))
        view.frame = NSRect(x: 0, y: 0, width: 300, height: 600)
        await eventually { view.outlineView.selectedRow >= 0 }
        #expect(context.pendingTreeReveal == nil)
        let node = view.outlineView.item(atRow: view.outlineView.selectedRow) as? ProjectTreeNode
        #expect(node?.path == "src/a.swift")
    }

    @Test func selectOpenedFilePathFollowsSelectedTabAndPanelPresence() async {
        let root = RepositoryRoot(path: "/r")
        let project = ProjectLocation(path: "/r")
        let context = ProjectContext(
            project: project, repository: Repository(root: root, git: git),
            layout: ProjectLayout(project: project, panels: PanelRegistry.standard.panelIDsByZone, store: NoLayoutStore()))
        #expect(context.selectOpenedFilePath == nil)
        context.editor.showCommitDiff(ObjectID("1111111111aa"), "src/x.swift")
        #expect(context.selectOpenedFilePath == "src/x.swift")
        #expect(Command.selectOpenedFile.id == .selectOpenedFile)

        let noProject = ProjectLayout(project: project, panels: [.bottom: [.terminal]], store: NoLayoutStore())
        let bare = ProjectContext(project: project, repository: Repository(root: root, git: git), layout: noProject)
        bare.editor.showCommitDiff(ObjectID("1111111111aa"), "src/x.swift")
        #expect(bare.selectOpenedFilePath == nil)
    }

    @Test func projectPanelHasSelectOpenedFileHeaderButton() {
        let descriptor = PanelDescriptor.projectTree(makeTree: { _ in
            ProjectTree(root: RepositoryRoot(path: "/r"), listing: MemoryDirectories(), ignore: FixedIgnore())
        })
        let action = descriptor.headerActions.first
        #expect(action?.symbol == "scope")
        #expect(action.map { ButtonTooltip.text($0.title, command: $0.command) } == "Select Opened File (⌥F1)")
    }

    @Test func openingFileCallsEditorPortAndDirectoryToggles() async {
        await disk.set("/r", [dir("src"), file("a.swift")])
        let (view, context) = makeView()
        var opened: [RepoPath] = []
        context.openFile = { opened.append($0) }
        await eventually { view.outlineView.numberOfRows == 3 }
        view.open([node(view, "a.swift")!])
        #expect(opened == ["a.swift"])
        view.open([node(view, "src")!])
        #expect(view.outlineView.isItemExpanded(node(view, "src")))
        #expect(opened == ["a.swift"])
    }

    @Test func contextMenuOffersRevealCopyAndIgnoredToggle() async {
        await disk.set("/r", [dir("build"), file("a.swift")])
        let (view, _) = makeView(ignored: ["build/"])
        await eventually { view.outlineView.numberOfRows == 3 }
        view.outlineView.selectRowIndexes(IndexSet(integer: view.outlineView.row(forItem: node(view, "a.swift"))), byExtendingSelection: false)
        let menu = view.outlineView.menu!
        view.menuNeedsUpdate(menu)
        let titles = menu.items.filter { !$0.isSeparatorItem }.map(\.title)
        #expect(titles == ["Open", "Reveal in Finder", "Copy Path", "Copy Relative Path", "Show Ignored Files"])

        view.copyPath(nil)
        #expect(NSPasteboard.general.string(forType: .string) == "/r/a.swift")
        view.copyRelativePath(nil)
        #expect(NSPasteboard.general.string(forType: .string) == "a.swift")

        view.toggleShowIgnored(nil)
        #expect(rows(view) == ["r", "a.swift"])
        view.toggleShowIgnored(nil)
        #expect(rows(view) == ["r", "build", "a.swift"])
    }

    @Test func contextMenuOfHTMLFileOffersOpenInBrowser() async throws {
        await disk.set("/r", [file("a.swift"), file("b.html"), file("c.HTM")])
        let browsers = RecordingBrowsers()
        let (view, _) = makeView(webBrowsers: browsers)
        await eventually { view.outlineView.numberOfRows == 4 }
        let row = { view.outlineView.row(forItem: node(view, $0)) }
        view.outlineView.selectRowIndexes(IndexSet([row("a.swift"), row("b.html"), row("c.HTM")]), byExtendingSelection: false)
        let menu = view.outlineView.menu!
        view.menuNeedsUpdate(menu)
        let titles = menu.items.filter { !$0.isSeparatorItem }.map(\.title)
        #expect(titles.prefix(2) == ["Open", "Open in Browser"])
        let submenu = try #require(menu.items.first { $0.title == "Open in Browser" }?.submenu)
        #expect(submenu.items.map(\.title) == ["Default Browser", "Safari", "Firefox"])

        view.openInBrowser(submenu.items[2])
        await eventually { browsers.opened.count == 2 }
        #expect(browsers.opened.map(\.path) == ["/r/b.html", "/r/c.HTM"])
        #expect(browsers.opened.map(\.browser) == [RecordingBrowsers.firefox, RecordingBrowsers.firefox])
    }

    @Test func watcherChangesUpdateTreeAndKeepExpansion() async throws {
        await disk.set("/r", [dir("src")])
        await disk.set("/r/src", [file("a.swift")])
        let watching = ManualWatching()
        let repository = Repository(root: RepositoryRoot(path: "/r"), git: git)
        let watcher = ManualFileWatching(watching: watching).makeWatcher(root: repository.root, repository: repository, openFiles: nil)
        let (view, _) = makeView(watcher: watcher, repository: repository)
        try await watcher.start()
        await eventually { view.outlineView.numberOfRows == 2 }
        view.outlineView.expandItem(node(view, "src"))
        await eventually { view.outlineView.numberOfRows == 3 }

        await disk.set("/r", [dir("src"), file("new.txt")])
        await disk.set("/r/src", [file("a.swift"), file("b.swift")])
        watching.send([FileSystemEvent(path: "/r/new.txt"), FileSystemEvent(path: "/r/src/b.swift")])
        await eventually { view.outlineView.numberOfRows == 5 }
        #expect(rows(view) == ["r", "src", "a.swift", "b.swift", "new.txt"])
        #expect(view.outlineView.isItemExpanded(node(view, "src")))
        watcher.stop()
    }
}

// MARK: - Окно проекта и наблюдение

@MainActor
@Suite(.serialized) struct ProjectWindowWatchingTests {
    @Test func windowStartsWatcherAndStopsItOnClose() async {
        let watching = ManualWatching()
        let git = StatusGit()
        let environment = ProjectWindowEnvironment(
            panels: .standard, layoutStore: NoLayoutStore(), fileWatching: ManualFileWatching(watching: watching)
        ) { project in
            Repository(root: RepositoryRoot(path: project.path), git: git)
        }
        let controller = MainWindowController(project: ProjectLocation(path: "/r"), environment: environment)
        controller.window?.setFrameAutosaveName("")
        let watcher = try! #require(controller.context.watcher)
        #expect(controller.context.openFiles != nil)
        await eventually { watcher.isRunning }
        #expect(watcher.isRunning)
        #expect(watching.startCount == 1)
        controller.close()
        #expect(!watcher.isRunning)
    }

    @Test func windowWithoutWatchingHasNoWatcher() {
        let environment = ProjectWindowEnvironment(panels: .standard, layoutStore: NoLayoutStore()) { project in
            Repository(root: RepositoryRoot(path: project.path), git: StatusGit())
        }
        let controller = MainWindowController(project: ProjectLocation(path: "/r"), environment: environment)
        controller.window?.setFrameAutosaveName("")
        #expect(controller.context.watcher == nil)
        controller.close()
    }
}

// MARK: - Show Diff и Rollback из дерева (⌘D, ⌥⌘Z)

@MainActor
@Suite(.serialized) struct ProjectTreeChangeActionsTests {
    private let disk = MemoryDirectories()
    private let git = StatusGit()

    private func makeView() async -> (ProjectTreeView, ProjectContext) {
        await disk.set("/r", [dir("src"), file("changed.txt"), file("clean.txt"), file("new.txt")])
        await disk.set("/r/src", [file("staged.txt")])
        git.set([
            StatusEntry(path: "changed.txt", workTree: .modified),
            StatusEntry(path: "src/staged.txt", index: .modified),
            StatusEntry(path: "new.txt", kind: .untracked),
        ])
        let root = RepositoryRoot(path: "/r")
        let project = ProjectLocation(path: "/r")
        let repository = Repository(root: root, git: git)
        await repository.refresh()
        let context = ProjectContext(
            project: project, repository: repository,
            layout: ProjectLayout(project: project, panels: PanelRegistry.standard.panelIDsByZone, store: NoLayoutStore()))
        let view = ProjectTreeView(context: context, tree: ProjectTree(root: root, listing: disk, ignore: FixedIgnore()))
        view.frame = NSRect(x: 0, y: 0, width: 300, height: 600)
        await eventually { view.outlineView.numberOfRows == 5 }
        return (view, context)
    }

    private func select(_ view: ProjectTreeView, _ names: [String]) {
        let rows = (0 ..< view.outlineView.numberOfRows).filter { row in
            (view.outlineView.item(atRow: row) as? ProjectTreeNode).map { names.contains($0.name) } ?? false
        }
        view.outlineView.selectRowIndexes(IndexSet(rows), byExtendingSelection: false)
    }

    private func menuItem(_ action: Selector) -> NSMenuItem {
        NSMenuItem(title: "", action: action, keyEquivalent: "")
    }

    @Test func showDiffOpensViewerForSelectedChangedFile() async {
        let (view, context) = await makeView()
        select(view, ["changed.txt"])
        #expect(view.validateMenuItem(menuItem(#selector(ProjectTreeView.showDiff(_:)))))
        view.showDiff(nil)
        let window = ChangeDiffWindows.controller(for: context)
        #expect(window?.viewer.source == .workingTree("changed.txt"))
        #expect(window?.window?.isVisible == true)

        select(view, ["new.txt"])
        view.showDiff(nil)
        #expect(window?.viewer.source == .untracked("new.txt"))
        window?.close()

        // Файл без изменений: пункт недоступен, окно не открывается.
        select(view, ["clean.txt"])
        #expect(!view.validateMenuItem(menuItem(#selector(ProjectTreeView.showDiff(_:)))))
    }

    @Test func diffWindowClosesWithProjectWindowAndIsNotReusedByAnotherProject() async {
        let (_, context) = await makeView()
        let projectWindow = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 200), styleMask: [.titled, .closable],
            backing: .buffered, defer: true)
        projectWindow.isReleasedWhenClosed = false
        #expect(ChangeDiffWindows.show("changed.txt", in: context, projectWindow: projectWindow))
        let diff = ChangeDiffWindows.controller(for: context)
        #expect(diff?.window?.isVisible == true)
        projectWindow.close()
        #expect(diff?.window?.isVisible == false)
        #expect(ChangeDiffWindows.controller(for: context) == nil)

        // Тот же адрес у нового контекста не получает окно старого проекта.
        #expect(ChangeDiffWindows.show("changed.txt", in: context, projectWindow: nil))
        let reopened = ChangeDiffWindows.controller(for: context)
        #expect(reopened !== diff && reopened?.context === context)
        reopened?.close()
    }

    @Test func rollbackAsksWithChangedFilesAndCancelLeavesThem() async {
        let (view, _) = await makeView()
        var asked: [RepoPath] = []
        view.confirmRollback = { paths, _ in
            asked = paths
            return false
        }
        select(view, ["clean.txt", "new.txt"])
        #expect(!view.validateMenuItem(menuItem(#selector(ProjectTreeView.rollbackSelected(_:)))))

        select(view, ["src", "changed.txt", "new.txt"])
        #expect(view.validateMenuItem(menuItem(#selector(ProjectTreeView.rollbackSelected(_:)))))
        view.rollbackSelected(nil)
        await eventually { !asked.isEmpty }
        #expect(Set(asked) == ["changed.txt", "src/staged.txt"])
        #expect(git.discarded.isEmpty && git.unstaged.isEmpty)
    }
}
