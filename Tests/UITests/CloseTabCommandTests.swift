import AppKit
import Core
import Testing
@testable import UI

private struct MemoryFiles: TextFileAccess {
    let files: [RepoPath: String]

    func read(_ path: RepoPath, maxBytes: Int) async throws(EditorFileError) -> FileReadResult {
        guard let text = files[path] else { throw EditorFileError(kind: .notFound, message: "нет") }
        return .content(Array(text.utf8))
    }

    func write(_ bytes: [UInt8], to path: RepoPath) async throws(EditorFileError) {}
}

/// ⌘W и ⇧⌘W: вкладка в окне проекта, окно в остальных окнах, закрытие проекта.
@MainActor
@Suite(.serialized) struct CloseTabCommandTests {
    private let project = ProjectLocation(path: "/tmp/meatproxyide-close-tab-test")

    private func makeWindow() -> MainWindowController {
        let environment = ProjectWindowEnvironment(
            panels: .standard, layoutStore: MemoryLayoutStore(),
            makeRepository: { project in Repository(root: RepositoryRoot(path: project.path), git: StubGit()) },
            makeEditor: { _, repository in
                EditorSession(files: MemoryFiles(files: ["a.swift": "a", "b.swift": "b"]), baseline: repository?.reader)
            })
        let controller = MainWindowController(project: project, environment: environment)
        controller.window?.orderFront(nil)
        return controller
    }

    private func makeController(project window: MainWindowController?, key: NSWindow? = nil) -> CommandController {
        CommandController(registry: .standard, keymap: .jetBrainsMacOS) {
            CommandContext(windows: nil, projectWindow: window, keyWindow: key ?? window?.window)
        }
    }

    private func settle() async {
        for _ in 0..<20 { await Task.yield() }
    }

    private func menuItem(_ controller: CommandController, _ id: CommandID) -> NSMenuItem? {
        let menu = controller.makeMainMenu(appName: "App")
        for top in menu.items {
            if let found = top.submenu?.items.first(where: { $0.commandID == id }) { return found }
        }
        return nil
    }

    // MARK: ⌘W в окне проекта

    @Test func closeTabClosesSelectedFileTabAndKeepsWindow() async throws {
        let window = makeWindow()
        defer { window.close() }
        let editor = window.context.editor
        await editor.open("a.swift")
        await editor.open("b.swift")
        let commands = makeController(project: window)

        #expect(commands.perform(.closeTab))
        await settle()
        #expect(editor.documents.map(\.path) == ["a.swift"])
        #expect(editor.selectedTab == .file("a.swift"))
        #expect(window.window?.isVisible == true, "окно проекта не закрыто")
    }

    @Test func closeTabClosesCommitDiffTabRegardlessOfFocus() async throws {
        let window = makeWindow()
        defer { window.close() }
        let editor = window.context.editor
        await editor.open("a.swift")
        editor.showCommitDiff(ObjectID("abc"), "x.swift")
        #expect(editor.selectedTab == .commitDiff)
        // Фокус не во вкладке диффа (поле ввода, как список лога): ⌘W всё равно закрывает выбранную вкладку.
        let field = NSTextField()
        window.window?.contentView?.addSubview(field)
        window.window?.makeFirstResponder(field)
        let commands = makeController(project: window)

        #expect(commands.perform(.closeTab))
        await settle()
        #expect(editor.commitDiff == nil)
        #expect(editor.documents.map(\.path) == ["a.swift"], "файл остался")
        #expect(window.window?.isVisible == true)
    }

    @Test func closeTabWithoutTabsKeepsWindowOpen() async {
        let window = makeWindow()
        defer { window.close() }
        let commands = makeController(project: window)
        #expect(window.context.editor.selectedTab == nil)
        #expect(commands.perform(.closeTab), "команда доступна: без вкладки только сигнал")
        await settle()
        #expect(window.window?.isVisible == true)
    }

    @Test func closeTabAsksAboutUnsavedChangesBeforeClosingFileTab() async throws {
        let window = makeWindow()
        defer { window.close() }
        let editor = window.context.editor
        await editor.open("a.swift")
        editor.markEdited("a.swift")
        let commands = makeController(project: window)

        #expect(commands.perform(.closeTab))
        await settle()
        let sheet = try #require(window.window?.attachedSheet, "вопрос «Сохранить?»")
        #expect(editor.document(for: "a.swift") != nil, "до ответа вкладка открыта")

        // «Отмена»: вкладка остаётся.
        window.window?.endSheet(sheet, returnCode: .alertThirdButtonReturn)
        await settle()
        #expect(editor.document(for: "a.swift") != nil)
        #expect(window.window?.isVisible == true)
    }

    // MARK: ⌘W в остальных окнах

    @Test func closeTabClosesNonProjectWindow() async {
        let other = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 300, height: 200), styleMask: [.titled, .closable],
            backing: .buffered, defer: false)
        other.isReleasedWhenClosed = false
        other.orderFront(nil)
        let commands = makeController(project: nil, key: other)
        let item = menuItem(commands, .closeTab)
        #expect(item.map(commands.validateMenuItem) == true)
        #expect(item?.title == "Close Window")

        #expect(commands.perform(.closeTab))
        #expect(other.isVisible == false)
    }

    @Test func closeTabIsDisabledForWindowsWithoutCloseButton() {
        let sheetLike = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 300, height: 200), styleMask: [.titled],
            backing: .buffered, defer: false)
        sheetLike.isReleasedWhenClosed = false
        let commands = makeController(project: nil, key: sheetLike)
        #expect(commands.perform(.closeTab) == false)
        #expect(makeController(project: nil, key: nil).perform(.closeTab) == false)
    }

    @Test func menuTitleFollowsKeyWindowKind() async {
        let window = makeWindow()
        defer { window.close() }
        let commands = makeController(project: window)
        let item = menuItem(commands, .closeTab)
        #expect(item.map(commands.validateMenuItem) == true)
        #expect(item?.title == "Close Tab")
    }

    // MARK: ⇧⌘W

    @Test func closeProjectIsInFileMenuWithShiftCommandW() {
        let commands = makeController(project: nil)
        let item = menuItem(commands, .closeProject)
        #expect(item?.title == "Close Project")
        #expect(item?.keyEquivalent == "w")
        #expect(item?.keyEquivalentModifierMask == [.command, .shift])
        #expect(commands.perform(.closeProject) == false, "без окна проекта недоступна")
        let tab = menuItem(commands, .closeTab)
        #expect(tab?.keyEquivalent == "w")
        #expect(tab?.keyEquivalentModifierMask == [.command])
    }

    @Test func closeProjectClosesWindowWithoutUnsavedChanges() async {
        let window = makeWindow()
        var closed = false
        window.onClose = { closed = true }
        let commands = makeController(project: window)
        #expect(commands.perform(.closeProject))
        await settle()
        #expect(closed)
        #expect(window.window?.isVisible == false)
    }

    @Test func closeProjectKeepsUnsavedCheck() async throws {
        let window = makeWindow()
        defer { window.close() }
        let editor = window.context.editor
        await editor.open("a.swift")
        editor.markEdited("a.swift")
        let commands = makeController(project: window)

        #expect(commands.perform(.closeProject))
        await settle()
        let sheet = try #require(window.window?.attachedSheet, "тот же вопрос, что у кнопки закрытия окна")
        window.window?.endSheet(sheet, returnCode: .alertThirdButtonReturn)
        await settle()
        #expect(window.window?.isVisible == true, "отмена оставляет окно")
    }
}

/// Подтверждение выхода: тексты и кнопки (сам диалог модальный, его не показываем).
@MainActor
@Suite struct QuitConfirmationTests {
    @Test func alertHasQuitDefaultCancelAndSuppression() {
        let alert = QuitConfirmation.makeAlert(appName: "MeatProxyIDE", projects: 2)
        #expect(alert.messageText == "Quit MeatProxyIDE?")
        #expect(alert.informativeText.contains("2 open projects"))
        #expect(alert.buttons.map(\.title) == ["Quit", "Cancel"])
        #expect(alert.showsSuppressionButton)
        #expect(alert.suppressionButton?.title == "Don't ask again")
        #expect(QuitConfirmation.makeAlert(appName: "App", projects: 1).informativeText.contains("1 open project "))
    }
}
