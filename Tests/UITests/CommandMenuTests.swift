import AppKit
import Core
import Testing
@testable import UI

/// Главное меню из реестра команд: пункты, сочетания JetBrains, доступность и срабатывание.
@MainActor
@Suite(.serialized) struct CommandMenuTests {
    private let project = ProjectLocation(path: "/tmp/meatproxyide-commands-test")

    private func makeWindow() -> MainWindowController {
        let environment = ProjectWindowEnvironment(panels: .standard, layoutStore: MemoryLayoutStore()) { project in
            Repository(root: RepositoryRoot(path: project.path), git: StubGit())
        }
        return MainWindowController(project: project, environment: environment)
    }

    private func makeController(
        _ registry: CommandRegistry = .standard, window: MainWindowController? = nil
    ) -> CommandController {
        CommandController(registry: registry, keymap: .jetBrainsMacOS) {
            CommandContext(windows: nil, projectWindow: window)
        }
    }

    private func item(_ menu: NSMenu, _ id: CommandID) -> NSMenuItem? {
        for top in menu.items {
            if let found = top.submenu?.items.first(where: { $0.commandID == id }) { return found }
        }
        return nil
    }

    private func settle() async {
        for _ in 0..<5 { await Task.yield() }
    }

    @Test func standardCommandsHaveNoRegistrationIssues() {
        #expect(CommandRegistry.standard.catalog(keymap: .jetBrainsMacOS).issues.isEmpty)
    }

    @Test func menuBarFollowsStandardOrder() {
        let menu = makeController().makeMainMenu(appName: "MeatProxyIDE")
        #expect(menu.items.map(\.title) == ["MeatProxyIDE", "File", "Edit", "View", "Navigate", "Git", "Window"])
        #expect(item(menu, .quit)?.title == "Quit MeatProxyIDE")
        // Группы разделены разделителем: Undo/Redo | Cut…Select All | Find in Files.
        #expect(menu.items[2].submenu?.items.filter(\.isSeparatorItem).count == 2)
    }

    /// Приёмка задачи: каждый хоткей MVP виден в меню с сочетанием JetBrains macOS.
    @Test func mvpShortcutsAreVisibleInMenu() {
        let menu = makeController().makeMainMenu(appName: "App")
        let f12 = String(Character(UnicodeScalar(NSF12FunctionKey)!))
        let expected: [(CommandID, String, NSEvent.ModifierFlags)] = [
            (.commit, "k", [.command]),
            (.push, "k", [.command, .shift]),
            (.updateProject, "t", [.command]),
            (.findInFiles, "f", [.command, .shift]),
            (.recentFiles, "e", [.command]),
            (.terminalToolWindow, f12, [.option]),
            (.projectToolWindow, "1", [.command]),
            (.commitToolWindow, "0", [.command]),
            (.gitToolWindow, "9", [.command]),
            (.showDiff, "d", [.command]),
            (.rollback, "z", [.command, .option]),
        ]
        for (id, key, modifiers) in expected {
            let menuItem = item(menu, id)
            #expect(menuItem?.keyEquivalent == key, "\(id)")
            #expect(menuItem?.keyEquivalentModifierMask == modifiers, "\(id)")
        }
        #expect(item(menu, .searchEverywhere)?.title == "Search Everywhere  (⇧⇧)")
        #expect(item(menu, .searchEverywhere)?.keyEquivalent == "")
    }

    @Test func responderCommandsUseTheResponderChain() {
        let menu = makeController().makeMainMenu(appName: "App")
        let copy = item(menu, .copy)
        #expect(copy?.action == #selector(NSText.copy(_:)))
        #expect(copy?.target == nil)
        #expect(copy?.keyEquivalent == "c")
    }

    @Test func stubsAndWindowCommandsAreDisabledWithoutProjectWindow() {
        let controller = makeController()
        let menu = controller.makeMainMenu(appName: "App")
        #expect(controller.validateMenuItem(item(menu, .push)!) == false)
        #expect(controller.validateMenuItem(item(menu, .projectToolWindow)!) == false)
        #expect(controller.perform(.commit) == false)
    }

    @Test func remotesIsDisabledWithoutProjectWindow() throws {
        var opened = 0
        let registry = CommandRegistry.standard.registering([.remotes { _, _ in opened += 1 }])
        let controller = makeController(registry)
        let menu = controller.makeMainMenu(appName: "App")
        let menuItem = try #require(item(menu, .hostingAccounts))
        #expect(menuItem.title == "Remotes…")
        #expect(menuItem.menu?.title == "Git")
        #expect(controller.validateMenuItem(menuItem) == false)
        #expect(controller.perform(.hostingAccounts) == false)
        #expect(opened == 0)
    }

    @Test func remotesOpensForTheProjectWindowWithoutChoosingAFolder() async {
        let window = makeWindow()
        var openedFor: [(ProjectContext, NSWindow?)] = []
        let registry = CommandRegistry.standard.registering([.remotes { openedFor.append(($0, $1)) }])
        let controller = makeController(registry, window: window)
        let menu = controller.makeMainMenu(appName: "App")
        #expect(controller.validateMenuItem(item(menu, .hostingAccounts)!))
        #expect(controller.perform(.hostingAccounts))
        #expect(openedFor.count == 1)
        #expect(openedFor.first?.0 === window.context)
        #expect(openedFor.first?.1 === window.window)
        await settle()
        window.close()
    }

    @Test func toolWindowShortcutsDriveTheProjectWindow() async {
        let window = makeWindow()
        let controller = makeController(window: window)
        let menu = controller.makeMainMenu(appName: "App")
        #expect(controller.validateMenuItem(item(menu, .projectToolWindow)!))

        // ⌘1 — как кнопка Project: панель открыта, значит зона прячется.
        #expect(controller.perform(.projectToolWindow))
        #expect(window.context.layout.layout.left.isVisible == false)

        // ⌘K открывает панель Commit; ⌥F12 и ⌘⇧F — панели снизу.
        #expect(controller.perform(.commit))
        #expect(window.context.layout.isShowing(.commit))
        // Terminal открыт по умолчанию: ⌥F12 прячет его, повтор возвращает.
        #expect(window.context.layout.isShowing(.terminal))
        #expect(controller.perform(.terminalToolWindow))
        #expect(!window.context.layout.isShowing(.terminal))
        #expect(controller.perform(.terminalToolWindow))
        #expect(window.context.layout.isShowing(.terminal))
        #expect(controller.perform(.findInFiles))
        #expect(window.context.layout.isShowing(.find))
        await settle()
        window.close()
    }

    @Test func keyEquivalentFromKeyboardReachesTheCommand() async throws {
        let window = makeWindow()
        let controller = makeController(window: window)
        let menu = controller.makeMainMenu(appName: "App")
        let event = try #require(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [.command], timestamp: 0, windowNumber: 0,
                context: nil, characters: "9", charactersIgnoringModifiers: "9", isARepeat: false, keyCode: 25))
        #expect(menu.performKeyEquivalent(with: event))
        #expect(window.context.layout.isShowing(.gitLog))
        await settle()
        window.close()
    }

    @Test func featureRegistrationReplacesStub() {
        var pushed = 0
        let registry = CommandRegistry.standard.registering([
            Command(id: .push, title: "Push…", menu: MenuPlacement(.git, group: 0, order: 200)) { _ in pushed += 1 },
        ])
        let controller = makeController(registry)
        let menu = controller.makeMainMenu(appName: "App")
        #expect(controller.validateMenuItem(item(menu, .push)!))
        #expect(controller.perform(.push))
        #expect(pushed == 1)
        #expect(item(menu, .push)?.keyEquivalent == "k")
    }

    @Test func doubleShiftRunsSearchEverywhere() throws {
        var searches = 0
        let registry = CommandRegistry.standard.registering([
            Command(id: .searchEverywhere, title: "Search Everywhere", menu: MenuPlacement(.navigate)) { _ in searches += 1 },
        ])
        let controller = makeController(registry)
        func flags(_ modifiers: NSEvent.ModifierFlags, _ time: TimeInterval) throws -> NSEvent {
            try #require(
                NSEvent.keyEvent(
                    with: .flagsChanged, location: .zero, modifierFlags: modifiers, timestamp: time, windowNumber: 0,
                    context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 56))
        }
        controller.handle(try flags(.shift, 1.0))
        controller.handle(try flags([], 1.05))
        controller.handle(try flags(.shift, 1.2))
        controller.handle(try flags([], 1.25))
        #expect(searches == 1)
    }
}

/// ⌘D и ⌥⌘Z: команды слота «Diff» заменяют заглушки и идут по цепочке ответчиков.
@MainActor
@Suite struct ChangeCommandsMenuTests {
    @Test func showDiffAndRollbackAreInMenuWithJetBrainsShortcuts() throws {
        let registry = CommandRegistry.standard.registering(Command.changeCommands)
        #expect(registry.catalog(keymap: .jetBrainsMacOS).issues.isEmpty)
        let controller = CommandController(registry: registry, keymap: .jetBrainsMacOS) {
            CommandContext(windows: nil, projectWindow: nil)
        }
        let menu = controller.makeMainMenu(appName: "App")
        let git = try #require(menu.items.first { $0.title == "Git" }?.submenu)
        let diff = try #require(git.items.first { $0.commandID == .showDiff })
        let rollback = try #require(git.items.first { $0.commandID == .rollback })
        #expect(diff.keyEquivalent == "d" && diff.keyEquivalentModifierMask == [.command])
        #expect(rollback.keyEquivalent == "z" && rollback.keyEquivalentModifierMask == [.command, .option])
        #expect(diff.action == #selector(ChangeActions.showDiff(_:)) && diff.target == nil)
        #expect(rollback.action == #selector(ChangeActions.rollbackSelected(_:)) && rollback.target == nil)
    }

    @Test func jumpToSourceIsInNavigateMenuOnF4ThroughResponderChain() throws {
        let registry = CommandRegistry.standard.registering(Command.changeCommands)
        #expect(registry.catalog(keymap: .jetBrainsMacOS).issues.isEmpty)
        let controller = CommandController(registry: registry, keymap: .jetBrainsMacOS) {
            CommandContext(windows: nil, projectWindow: nil)
        }
        let menu = controller.makeMainMenu(appName: "App")
        let navigate = try #require(menu.items.first { $0.title == "Navigate" }?.submenu)
        let jump = try #require(navigate.items.first { $0.commandID == .diffJumpToSource })
        #expect(jump.title == "Jump to Source")
        #expect(jump.keyEquivalent == String(UnicodeScalar(NSF4FunctionKey)!) && jump.keyEquivalentModifierMask.isEmpty)
        #expect(jump.action == #selector(DiffSourceActions.jumpToSource(_:)) && jump.target == nil)
    }

    @Test func rollbackDialogListsFiles() {
        let text = RollbackConfirmation.message(for: (1...12).map { RepoPath("f\($0).txt") }, limit: 10)
        #expect(text.title == "Rollback 12 files?")
        #expect(text.details.hasPrefix("f1.txt\nf2.txt"))
        #expect(text.details.contains("…and 2 more"))
        #expect(RollbackConfirmation.message(for: ["a/b.txt"]).title == "Rollback b.txt?")
    }
}
