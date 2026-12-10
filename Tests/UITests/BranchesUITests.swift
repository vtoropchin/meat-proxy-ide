import AppKit
import Core
import SwiftUI
import Testing
@testable import UI

/// Попап веток и команды синхронизации: регистрация в меню, сочетания, отрисовка форм.
@MainActor
@Suite(.serialized) struct BranchesUITests {
    private let project = ProjectLocation(path: "/tmp/meatproxyide-branches-test")

    private func makeWindow() -> MainWindowController {
        let environment = ProjectWindowEnvironment(panels: .standard, layoutStore: MemoryLayoutStore()) { project in
            Repository(root: RepositoryRoot(path: project.path), git: StubGit())
        }
        return MainWindowController(project: project, environment: environment)
    }

    private func menuItem(_ menu: NSMenu, _ id: CommandID) -> NSMenuItem? {
        menu.items.lazy.compactMap { $0.submenu?.items.first { $0.commandID == id } }.first
    }

    @Test func syncCommandsReplaceStubsWithJetBrainsShortcuts() async {
        let registry = CommandRegistry.standard.registering(Command.branchSyncCommands)
        #expect(registry.catalog(keymap: .jetBrainsMacOS).issues.isEmpty)
        let window = makeWindow()
        let controller = CommandController(registry: registry, keymap: .jetBrainsMacOS) {
            CommandContext(windows: nil, projectWindow: window)
        }
        let menu = controller.makeMainMenu(appName: "App")
        let push = try? #require(menuItem(menu, .push))
        let update = try? #require(menuItem(menu, .updateProject))
        #expect(push?.keyEquivalent == "k" && push?.keyEquivalentModifierMask == [.command, .shift])
        #expect(update?.keyEquivalent == "t" && update?.keyEquivalentModifierMask == [.command])
        #expect(menuItem(menu, .branchesFetch)?.title == "Fetch")
        #expect(controller.validateMenuItem(push!) && controller.validateMenuItem(update!))

        // Fetch через меню проходит через модель окна и оставляет результат в статус-баре.
        #expect(controller.perform(.branchesFetch))
        for _ in 0..<50 where window.context.branches.notice == nil { await Task.yield() }
        #expect(window.context.branches.notice == "Fetched all remotes")
        window.close()
    }

    @Test func popoverRendersListAndForms() async {
        let repository = Repository(root: RepositoryRoot(path: project.path), git: StubGit())
        await repository.refresh()
        let model = BranchesModel(repository: repository)
        let entry = BranchEntry(
            ref: Ref(fullName: "refs/remotes/origin/topic", kind: .remoteBranch, target: ObjectID("a")), kind: .remote("origin"))
        let modes: [BranchesPopoverMode] = [
            .list, .newBranch(startPoint: nil), .newBranch(startPoint: entry), .rename(entry), .confirmDelete(entry),
        ]
        for mode in modes {
            let view = NSHostingView(rootView: BranchesPopover(model: model, perform: { _ in }, mode: mode))
            view.frame = NSRect(x: 0, y: 0, width: 340, height: 420)
            view.layoutSubtreeIfNeeded()
            #expect(view.fittingSize.width > 0, "\(mode)")
        }
    }

    @Test func popoverActionsRunOnModel() async {
        let repository = Repository(root: RepositoryRoot(path: project.path), git: StubGit())
        await repository.refresh()
        let model = BranchesModel(repository: repository)
        await BranchesPopoverAction.create(name: "new", startPoint: nil, checkout: true).run(on: model)
        #expect(model.notice == "Created and checked out new")
        await BranchesPopoverAction.create(name: "bad name", startPoint: nil, checkout: true).run(on: model)
        #expect(model.failure?.title == "Cannot create branch")
    }
}
