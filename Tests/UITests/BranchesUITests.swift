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
        for _ in 0..<50 where window.context.branches?.notice == nil { await Task.yield() }
        #expect(window.context.branches?.notice == "Fetched all remotes")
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

    @Test func branchMenuMatchesJetBrainsActions() {
        func entry(_ name: String, kind: Ref.Kind, head: Bool = false) -> BranchEntry {
            let ref = Ref(fullName: name, kind: kind, target: ObjectID("a"), isHead: head)
            return BranchEntry(ref: ref, kind: kind == .localBranch ? .local : .remote("origin"))
        }
        func titles(_ items: [BranchMenuItem?]) -> [String] { items.map { $0?.title ?? "-" } }
        let current = entry("refs/heads/main", kind: .localBranch, head: true)
        #expect(titles(BranchMenuItem.items(for: current, current: "main")) == ["New Branch from 'main'…", "-", "Rename…"])
        let remote = entry("refs/remotes/origin/topic", kind: .remoteBranch)
        #expect(titles(BranchMenuItem.items(for: remote, current: "main")) == [
            "Checkout", "New Branch from 'origin/topic'…", "-", "Merge 'origin/topic' into 'main'",
            "Rebase 'main' onto 'origin/topic'", "-", "Delete…",
        ])

        var ran: [String] = []
        let menu = BranchMenuItem.menu(BranchMenuItem.items(for: remote, current: "main")) { command in
            if case .perform(.checkout(let target)) = command { ran.append(target.name) }
        }
        #expect(menu.items.count == 7 && menu.items[2].isSeparatorItem)
        menu.performActionForItem(at: 0)
        #expect(ran == ["origin/topic"])
    }

    @Test func treeRowsUseGitCommitAndFolderIcons() {
        #expect(BranchRow.branchIcon == .octicon(.gitCommit))
        #expect(BranchRow.folderSymbol == "folder")
        #expect(NSImage(systemSymbolName: BranchRow.folderSymbol, accessibilityDescription: nil) != nil)
    }

    @Test func syncButtonsKeepPopoverOpen() {
        let entry = BranchEntry(
            ref: Ref(fullName: "refs/heads/topic", kind: .localBranch, target: ObjectID("a")), kind: .local)
        let open: [BranchesPopoverAction] = [.fetch, .update, .push]
        let closing: [BranchesPopoverAction] = [
            .checkout(entry), .merge(entry), .rebase(entry), .delete(entry), .rename(entry, to: "x"),
            .create(name: "x", startPoint: nil, checkout: true),
        ]
        #expect(open.map(\.closesPopover) == [false, false, false])
        #expect(closing.map(\.closesPopover) == Array(repeating: true, count: closing.count))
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
