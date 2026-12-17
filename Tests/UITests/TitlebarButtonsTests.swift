import AppKit
import Core
import Synchronization
import Testing
@testable import UI

/// Кнопки проекта и ветки в заголовке окна проекта. Меню только строится, не открывается:
/// `NSMenu.popUp` — вложенный цикл событий.
@MainActor
@Suite(.serialized) struct TitlebarButtonsTests {
    private let project = ProjectLocation(path: "/tmp/meatproxyide-titlebar-test")

    private func makeWindow(hasRepository: Bool) -> MainWindowController {
        let environment = ProjectWindowEnvironment(panels: .standard, layoutStore: MemoryLayoutStore()) { project in
            Repository(root: RepositoryRoot(path: project.path), git: StubGit())
        }
        let controller = MainWindowController(project: project, hasRepository: hasRepository, environment: environment)
        controller.window?.setFrameAutosaveName("")
        return controller
    }

    private func buttons(_ window: MainWindowController) throws -> TitlebarButtonsController {
        let accessories = try #require(window.window?.titlebarAccessoryViewControllers)
        return try #require(accessories.compactMap { $0 as? TitlebarButtonsController }.first)
    }

    @Test func projectWindowHidesStandardTitleAndPathMenu() throws {
        let controller = makeWindow(hasRepository: true)
        defer { controller.close() }
        let window = try #require(controller.window)
        #expect(window.titleVisibility == .hidden)
        #expect(window.title == project.name)
        #expect(window.subtitle.isEmpty)
        #expect(window.representedURL == nil)
        #expect(try buttons(controller).layoutAttribute == .leading)
    }

    @Test func gitWindowHasProjectAndBranchButtons() throws {
        let controller = makeWindow(hasRepository: true)
        defer { controller.close() }
        let accessory = try buttons(controller)
        #expect(accessory.projectButton.superview != nil)
        #expect(accessory.branchButton != nil)
        #expect(accessory.branchButton?.superview != nil)
    }

    @Test func folderWindowHasOnlyProjectButton() throws {
        let controller = makeWindow(hasRepository: false)
        defer { controller.close() }
        let accessory = try buttons(controller)
        #expect(accessory.projectButton.superview != nil)
        #expect(accessory.branchButton == nil)
    }

    @Test func accessoryWidensWhenTheBranchNameGrows() async throws {
        let box = MutexBox("main")
        let environment = ProjectWindowEnvironment(panels: .standard, layoutStore: MemoryLayoutStore()) { project in
            Repository(root: RepositoryRoot(path: project.path), git: StubGit(branchName: { box.value }))
        }
        let controller = MainWindowController(project: project, environment: environment)
        defer { controller.close() }
        let window = try #require(controller.window)
        window.setFrameAutosaveName("")
        let repository = try #require(controller.context.repository)
        let accessory = try buttons(controller)
        await repository.refresh()
        window.layoutIfNeeded()
        let before = accessory.view.frame.width

        box.value = "feature/a-much-longer-branch-name"
        for _ in 0..<100 where accessory.view.frame.width < before + 40 {
            await repository.refresh()
            try await Task.sleep(for: .milliseconds(30))
            window.layoutIfNeeded()
        }
        #expect(accessory.view.frame.width >= before + 40)
    }

    @Test func branchButtonsUseTheGitCommitIcon() {
        #expect(BranchButtonLabel.icon == .octicon(.gitCommit))
        #expect(PanelIcon.Octicon.gitCommit.image != nil)
    }
}

private final class MutexBox: Sendable {
    private let storage: Mutex<String>

    init(_ value: String) {
        storage = Mutex(value)
    }

    var value: String {
        get { storage.withLock { $0 } }
        set { storage.withLock { $0 = newValue } }
    }
}

@MainActor
@Suite struct ProjectMenuBuilderTests {
    private let current = ProjectLocation(path: "/srv/current")
    private let other = ProjectLocation(path: "/srv/other")
    private let recent = ProjectLocation(path: "/srv/recent")

    @MainActor
    private final class Recorder {
        var calls: [String] = []
        func actions(open: [ProjectLocation], recent: [ProjectLocation]) -> ProjectMenuActions {
            ProjectMenuActions(
                projects: { (open, recent) },
                chooseAndOpen: { self.calls.append("open") },
                clone: { self.calls.append("clone") },
                focus: { self.calls.append("focus \($0.path)") },
                openRecent: { self.calls.append("recent \($0.path)") })
        }
    }

    private func click(_ item: NSMenuItem) {
        _ = item.target?.perform(item.action, with: item)
    }

    @Test func menuListsActionsAndSections() {
        let recorder = Recorder()
        let menu = ProjectMenuBuilder.menu(
            current: current, actions: recorder.actions(open: [other, current], recent: [recent, current]),
            homeDirectory: "/Users/me")
        let titles = menu.items.map { $0.isSeparatorItem ? "—" : $0.attributedTitle?.string ?? $0.title }
        #expect(titles == [
            "Open…", "Clone Repository…", "—",
            "Open Projects", "other\n/srv/other", "current\n/srv/current", "—",
            "Recent Projects", "recent\n/srv/recent",
        ])
        #expect(menu.items[5].state == .on)
        #expect(menu.items[4].state == .off)
        #expect(menu.items[4].image != nil)
    }

    @Test func emptySectionsAreNotShown() {
        let recorder = Recorder()
        let menu = ProjectMenuBuilder.menu(
            current: current, actions: recorder.actions(open: [], recent: []), homeDirectory: "")
        #expect(menu.items.map(\.title) == ["Open…", "Clone Repository…"])
    }

    @Test func itemsRunTheirActions() {
        let recorder = Recorder()
        let menu = ProjectMenuBuilder.menu(
            current: current, actions: recorder.actions(open: [other, current], recent: [recent]),
            homeDirectory: "")
        for index in [0, 1, 4, 8] { click(menu.items[index]) }
        #expect(recorder.calls == ["open", "clone", "focus /srv/other", "recent /srv/recent"])
    }
}
