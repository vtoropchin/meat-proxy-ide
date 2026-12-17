import AppKit
import Core
import SwiftUI
import Testing
@testable import UI

@MainActor
@Suite struct PanelRegistryTests {
    @Test func standardRegistryHasAllMVPStubsInTheirZones() {
        let registry = PanelRegistry.standard
        #expect(registry.panels(in: .left).map(\.id) == [.project, .commit])
        #expect(registry.panels(in: .bottom).map(\.id) == [.terminal, .gitLog, .find])
        #expect(registry.panels(in: .right).isEmpty)
        #expect(registry.panelIDsByZone[.right] == [])
    }

    @Test func registeringTheSameIDReplacesStubWithoutTouchingOthers() {
        let real = PanelDescriptor(id: .terminal, title: "Real Terminal", zone: .bottom, order: 100, symbol: "x") { _ in
            Text("real")
        }
        let registry = PanelRegistry.standard.registering([real])
        #expect(registry.descriptor(for: .terminal)?.title == "Real Terminal")
        #expect(registry.panels(in: .bottom).map(\.id) == [.terminal, .gitLog, .find])
        #expect(registry.panels(in: .left).count == 2)
    }

    @Test func newPanelsAreOrderedByOrderThenID() {
        let registry = PanelRegistry.standard.registering([
            .placeholder("problems", "Problems", .bottom, order: 150, symbol: "x"),
            .placeholder("structure", "Structure", .right, order: 100, symbol: "x"),
            .placeholder("bookmarks", "Bookmarks", .right, order: 100, symbol: "x"),
        ])
        #expect(registry.panels(in: .bottom).map(\.id) == [.terminal, "problems", .gitLog, .find])
        #expect(registry.panels(in: .right).map(\.id) == ["bookmarks", "structure"])
    }
}

@Suite struct BranchStatusTextTests {
    @Test func noStatusYet() {
        #expect(BranchStatusText(status: nil) == BranchStatusText(branch: "—", sync: nil))
    }

    @Test func branchWithUpstreamShowsAheadBehind() {
        let status = WorkingTreeStatus(
            branch: BranchStatus(name: "main", upstream: "origin/main", ahead: 2, behind: 1), entries: [])
        let text = BranchStatusText(status: status)
        #expect(text.branch == "main")
        #expect(text.sync == "↑2 ↓1")
    }

    @Test func branchWithoutUpstreamHasNoSync() {
        let text = BranchStatusText(status: WorkingTreeStatus(branch: BranchStatus(name: "feature"), entries: []))
        #expect(text == BranchStatusText(branch: "feature", sync: nil))
    }

    @Test func detachedHeadShowsShortCommit() {
        let head = ObjectID("0123456789abcdef0123456789abcdef01234567")
        let text = BranchStatusText(status: WorkingTreeStatus(branch: BranchStatus(head: head), entries: []))
        #expect(text.branch == "HEAD @ 01234567")
    }
}

/// Окно проекта целиком: зоны, переключение панелей, перетаскивание и восстановление раскладки.
@MainActor
@Suite(.serialized) struct MainWindowLayoutTests {
    private let project = ProjectLocation(path: "/tmp/meatproxyide-layout-test")

    private func makeWindow(store: MemoryLayoutStore, panels: PanelRegistry = .standard) -> MainWindowController {
        let environment = ProjectWindowEnvironment(panels: panels, layoutStore: store) { project in
            Repository(root: RepositoryRoot(path: project.path), git: StubGit())
        }
        let controller = MainWindowController(project: project, environment: environment)
        controller.window?.setFrameAutosaveName("")
        controller.window?.setContentSize(NSSize(width: 1200, height: 800))
        controller.window?.layoutIfNeeded()
        return controller
    }

    private func layoutController(_ controller: MainWindowController) -> MainLayoutViewController {
        controller.window!.contentViewController as! MainLayoutViewController
    }

    private func zone(_ controller: MainWindowController, _ zone: PanelZone) -> NSView {
        layoutController(controller).zoneView(zone)!
    }

    private func settle(_ controller: MainWindowController) async {
        // Изменения модели применяются задачей на главном акторе.
        for _ in 0..<5 { await Task.yield() }
        controller.window?.layoutIfNeeded()
    }

    @Test func defaultWindowEmbedsStubPanelsAtStoredSizes() async {
        let controller = makeWindow(store: MemoryLayoutStore())
        await settle(controller)
        let left = zone(controller, .left)
        let bottom = zone(controller, .bottom)
        #expect(!left.isHidden && !bottom.isHidden)
        #expect(zone(controller, .right).isHidden)
        #expect(abs(left.frame.width - 280) < 1)
        #expect(abs(bottom.frame.height - 240) < 1)
        controller.close()
    }

    @Test func togglingPanelsShowsAndHidesZones() async {
        let store = MemoryLayoutStore()
        let controller = makeWindow(store: store)
        controller.togglePanel(.project)
        await settle(controller)
        #expect(zone(controller, .left).isHidden)

        controller.showPanel(.commit)
        await settle(controller)
        #expect(!zone(controller, .left).isHidden)
        #expect(controller.context.layout.layout.left.activePanel == .commit)
        #expect(store.layout?.left.activePanel == .commit)
        controller.close()
    }

    @Test func layoutIsRestoredInANewWindow() async {
        let store = MemoryLayoutStore()
        let first = makeWindow(store: store)
        await settle(first)
        first.showPanel(.gitLog)
        first.context.layout.resize(.left, to: 360)
        first.context.layout.resize(.bottom, to: 300)
        first.toggleZone(.left)
        first.toggleZone(.left)
        await settle(first)
        first.close()

        let second = makeWindow(store: store)
        await settle(second)
        #expect(second.context.layout.layout.bottom.activePanel == .gitLog)
        #expect(abs(zone(second, .left).frame.width - 360) < 1)
        #expect(abs(zone(second, .bottom).frame.height - 300) < 1)
        second.close()
    }

    @Test func shrinkingTheWindowKeepsZonesAtMinimumAndRestoresStoredSizes() async {
        let store = MemoryLayoutStore()
        let panels = PanelRegistry.standard.registering([.placeholder("structure", "Structure", .right, order: 100, symbol: "x")])
        let controller = makeWindow(store: store, panels: panels)
        await settle(controller)
        controller.showPanel("structure")
        await settle(controller)
        let window = controller.window!
        // Минимум окна учитывает видимые зоны: 40+40 полосы, 160+160 зоны, 240 редактор, 2 разделителя.
        #expect(window.contentMinSize.width >= 640)
        #expect(window.contentMinSize.width >= 40 + 40 + 160 + 160 + 240 + 2)

        window.setContentSize(window.contentMinSize)
        controller.windowDidResize(Notification(name: NSWindow.didResizeNotification))
        await settle(controller)
        #expect(zone(controller, .left).frame.width >= 160 - 0.5)
        #expect(zone(controller, .right).frame.width >= 160 - 0.5)
        #expect(store.layout?.left.size == 280, "подгонка под окно не записывается в раскладку")

        window.setContentSize(NSSize(width: 1400, height: 800))
        controller.windowDidResize(Notification(name: NSWindow.didResizeNotification))
        await settle(controller)
        #expect(abs(zone(controller, .left).frame.width - 280) < 1)
        #expect(abs(zone(controller, .right).frame.width - 280) < 1)
        controller.close()
    }

    @Test func draggingADividerIsRecordedInTheLayout() async {
        let store = MemoryLayoutStore()
        let controller = makeWindow(store: store)
        await settle(controller)
        let split = layoutController(controller).sideSplitView
        split.setPosition(400, ofDividerAt: 0)
        #expect(store.layout == nil, "перетаскивание ещё идёт — раскладка не записана")
        layoutController(controller).dividerDragEnded()
        await settle(controller)
        #expect(abs((store.layout?.left.size ?? 0) - 400) < 1)
        controller.close()
    }
}

@MainActor
final class MemoryLayoutStore: WindowLayoutStore {
    var layout: WindowLayout?
    func loadLayout(for project: ProjectLocation) -> WindowLayout? { layout }
    func saveLayout(_ layout: WindowLayout, for project: ProjectLocation) { self.layout = layout }
}

/// git, у которого всё пусто: окно не ходит в настоящий репозиторий.
struct StubGit: GitClient {
    var branchName: @Sendable () -> String = { "main" }

    func status() async throws -> WorkingTreeStatus { WorkingTreeStatus(branch: BranchStatus(name: branchName()), entries: []) }
    func inProgressOperation() async throws -> InProgressOperation { .none }
    func diff(_ target: DiffTarget, paths: [RepoPath], contextLines: Int) async throws -> [FileDiff] { [] }
    func content(of path: RepoPath, at version: FileVersion) async throws -> [UInt8] { [] }
    func log(_ query: LogQuery) async throws -> [Commit] { [] }
    func refs() async throws -> [Ref] { [] }
    func remotes() async throws -> [Remote] { [] }
    func stage(_ paths: [RepoPath]) async throws {}
    func unstage(_ paths: [RepoPath]) async throws {}
    func applyToIndex(_ patch: IndexPatch) async throws {}
    func discardWorkingTreeChanges(_ paths: [RepoPath]) async throws {}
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

/// Пример из docs/panels.md: так задача объявляет и регистрирует свою панель.
extension PanelDescriptor {
    static var sampleProblems: PanelDescriptor {
        PanelDescriptor(id: "problems", title: "Problems", zone: .right, order: 100, symbol: "exclamationmark.triangle") { context in
            Text(context.project.name)
        }
    }
}

@MainActor
@Suite struct PanelRegistrationExampleTests {
    @Test func documentedRegistrationAndEditorAreaCompose() {
        var editorCalls = 0
        let registry = PanelRegistry.standard
            .registering([.sampleProblems])
            .withEditorArea { _ in
                editorCalls += 1
                return NSView()
            }
        #expect(registry.panels(in: .right).map(\.id) == ["problems"])
        let context = ProjectContext(
            project: ProjectLocation(path: "/tmp/p"),
            repository: Repository(root: RepositoryRoot(path: "/tmp/p"), git: StubGit()),
            layout: ProjectLayout(project: ProjectLocation(path: "/tmp/p"), panels: registry.panelIDsByZone, store: MemoryLayoutStore())
        )
        _ = registry.makeEditorArea(context)
        #expect(editorCalls == 1)
        #expect(context.layout.layout.right.activePanel == "problems")
    }
}

@MainActor
@Suite struct FittedSideSizesTests {
    @Test func fitsWhenThereIsRoom() {
        let fitted = MainLayoutViewController.fittedSideSizes(width: 1200, divider: 1, left: 280, right: 280)
        #expect(fitted.left == 280 && fitted.right == 280)
    }

    @Test func takesFromRightThenLeftDownToMinimum() {
        // Нужно 900+280+240+2 = 1422, есть 1100: нехватка 322 — правая до 160 (−120), левая −202.
        let fitted = MainLayoutViewController.fittedSideSizes(width: 1100, divider: 1, left: 900, right: 280)
        #expect(fitted.right == 160)
        #expect(fitted.left == 698)
    }

    @Test func hiddenZonesStayNil() {
        let fitted = MainLayoutViewController.fittedSideSizes(width: 500, divider: 1, left: 400, right: nil)
        #expect(fitted.right == nil)
        #expect(fitted.left == 259)
    }
}
