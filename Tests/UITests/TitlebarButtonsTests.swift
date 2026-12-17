import AppKit
import Core
import SwiftUI
import Synchronization
import Testing
@testable import UI

/// Кнопки проекта и ветки в заголовке окна проекта. Попапы не показываются: проверяется
/// состояние кнопки и содержимое попапа.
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

/// Кнопка проекта и её попап вне окна: `NSPopover` не показывается.
@MainActor
@Suite struct ProjectTitleButtonTests {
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

    private func button(_ recorder: Recorder, presentation: ProjectPopoverPresentation) -> ProjectTitleButton {
        let actions = recorder.actions(open: [other, current], recent: [recent, current])
        return ProjectTitleButton(project: current, actions: { actions }, presentation: presentation)
    }

    @Test func clickTogglesThePopover() {
        let presentation = ProjectPopoverPresentation()
        let button = button(Recorder(), presentation: presentation)
        #expect(!presentation.isPresented)
        button.toggle()
        #expect(presentation.isPresented)
        button.toggle()
        #expect(!presentation.isPresented)
    }

    @Test func popoverGetsOpenAndRecentProjects() {
        let sections = button(Recorder(), presentation: ProjectPopoverPresentation()).sections
        #expect(sections.map(\.kind) == [.open, .recent])
        #expect(sections.map { $0.items.map(\.project) } == [[other, current], [recent]])
        #expect(sections[0].items.map(\.isCurrent) == [false, true])
    }

    @Test func rowsRunTheirActions() {
        let recorder = Recorder()
        let actions = recorder.actions(open: [other, current], recent: [recent])
        let switcher = ProjectSwitcher(sections: ProjectMenu.sections(
            current: current, open: [other], recent: [recent], homeDirectory: ""))
        for row in switcher.rows { actions.activate(row) }
        #expect(recorder.calls == ["open", "clone", "focus /srv/other", "recent /srv/recent"])
    }

    @Test func activationClosesThePopoverThenRunsTheAction() async throws {
        let recorder = Recorder()
        let presentation = ProjectPopoverPresentation()
        let button = button(recorder, presentation: presentation)
        button.toggle()
        button.activate(.action(.clone))
        #expect(!presentation.isPresented)
        for _ in 0..<200 where recorder.calls.isEmpty {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(recorder.calls == ["clone"])
    }

    @Test func popoverRendersAtTheBranchesPopoverWidth() {
        let view = NSHostingView(rootView: ProjectsPopover(
            sections: button(Recorder(), presentation: ProjectPopoverPresentation()).sections, activate: { _ in }))
        #expect(view.fittingSize.width == PopoverListMetrics.width)
        #expect(view.fittingSize.height > PopoverListMetrics.listHeight)
    }

    @Test func actionIconsExist() {
        for action in ProjectSwitcher.Action.allCases {
            let symbol = ProjectPopoverRow.symbol(for: action)
            #expect(NSImage(systemSymbolName: symbol, accessibilityDescription: nil) != nil)
        }
    }
}
