import AppKit
import Core
import Testing
@testable import UI

// MARK: - Фейки

private actor FakeDisk: FileOperating, DirectoryListing {
    var items: [String: FileItemKind]
    var log: [String] = []

    init(_ items: [String: FileItemKind]) { self.items = items }

    func entries(atPath path: String) async throws -> [DirectoryEntry] {
        items.compactMap { key, kind in
            guard key.hasPrefix(path + "/") else { return nil }
            let name = String(key.dropFirst(path.count + 1))
            guard !name.contains("/") else { return nil }
            return DirectoryEntry(name: name, isDirectory: kind == .directory)
        }
    }

    func kind(atPath path: String) async -> FileItemKind? { items[path] }
    func canonicalPath(ofDirectory path: String) async -> String? { items[path] == .directory ? path : nil }
    func isSameItem(atPath first: String, andPath second: String) async -> Bool { first == second }

    func copyItem(atPath source: String, toPath destination: String) async throws(FileOperationError) {
        log.append("copy \(source) -> \(destination)")
        items[destination] = items[source] ?? .file
    }

    func moveItem(atPath source: String, toPath destination: String) async throws(FileOperationError) {
        log.append("move \(source) -> \(destination)")
        items[destination] = items[source]
        items[source] = nil
    }

    func trashItem(atPath path: String) async throws(FileOperationError) {
        log.append("trash \(path)")
        items[path] = nil
    }
}

@MainActor
private final class FakePrompts: FileOperationPrompting {
    var name: String?
    var directory: String?
    var copyRequest: CopyRequest?
    var confirms = true
    var deletions: [DeletePrompt] = []

    func askName(_ prompt: NamePrompt) async -> String? { name }
    func askDirectory(_ prompt: DirectoryPrompt) async -> String? { directory }
    func askCopy(_ prompt: CopyPrompt) async -> CopyRequest? { copyRequest }
    func confirmDelete(_ prompt: DeletePrompt) async -> Bool {
        deletions.append(prompt)
        return confirms
    }
    func showError(_ message: String) async {}
}

private struct NothingIgnored: IgnoreChecking {
    func ignoredPaths(_ paths: [RepoPath]) async throws -> Set<RepoPath> { [] }
}

@MainActor
private final class NoLayoutStore: WindowLayoutStore {
    func loadLayout(for project: ProjectLocation) -> WindowLayout? { nil }
    func saveLayout(_ layout: WindowLayout, for project: ProjectLocation) {}
}

// MARK: - Действия дерева

@MainActor
@Suite(.serialized) final class ProjectTreeFileActionsTests {
    private let disk = FakeDisk([
        "/r": .directory, "/r/src": .directory, "/r/src/main.swift": .file,
        "/r/a.txt": .file, "/r/b.txt": .file,
    ])
    private let prompts = FakePrompts()
    private let pasteboard = NSPasteboard.withUniqueName()
    private let view: ProjectTreeView
    private let context: ProjectContext
    private let window: NSWindow

    init() async {
        let project = ProjectLocation(path: "/r")
        context = ProjectContext(
            project: project, repository: nil,
            layout: ProjectLayout(project: project, panels: PanelRegistry.standard.panelIDsByZone, store: NoLayoutStore()),
            fileOperating: disk)
        let tree = ProjectTree(root: RepositoryRoot(path: "/r"), listing: disk, ignore: NothingIgnored())
        view = ProjectTreeView(context: context, tree: tree)
        view.pasteboard = pasteboard
        view.fileOperationPrompts = prompts
        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 300, height: 600), styleMask: [.titled], backing: .buffered,
            defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = view
        await view.loadRoot()
    }

    isolated deinit {
        pasteboard.releaseGlobally()
    }

    private func select(_ paths: RepoPath...) {
        let outline = view.outlineView
        let rows = (0..<outline.numberOfRows).filter { row in
            (outline.item(atRow: row) as? ProjectTreeNode).map { paths.contains($0.path) } ?? false
        }
        outline.selectRowIndexes(IndexSet(rows), byExtendingSelection: false)
        window.makeFirstResponder(outline)
    }

    /// Действие по цепочке ответчиков от дерева, как из меню Edit, и ожидание его задачи.
    private func send(_ action: Selector) async {
        #expect(view.outlineView.tryToPerform(action, with: nil))
        await view.fileTask?.value
    }

    private func pressKey(_ keyCode: UInt16, _ characters: String, modifiers: NSEvent.ModifierFlags = []) async {
        let event = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: window.windowNumber,
            context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false,
            keyCode: keyCode)!
        view.outlineView.keyDown(with: event)
        await view.fileTask?.value
    }

    private var pasteboardPaths: [String] {
        let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
        return (urls ?? []).map(\.path)
    }

    // MARK: Буфер (D4)

    @Test func copyPutsFileURLsOnThePasteboard() async {
        select("a.txt", "b.txt")
        await send(#selector(NSText.copy(_:)))
        #expect(pasteboardPaths == ["/r/a.txt", "/r/b.txt"])
        #expect(!(pasteboard.types ?? []).contains(.projectTreeCut))
    }

    @Test func cutMarksThePasteboard() async {
        select("a.txt")
        await send(#selector(NSText.cut(_:)))
        #expect(pasteboardPaths == ["/r/a.txt"])
        #expect((pasteboard.types ?? []).contains(.projectTreeCut))
    }

    @Test func pasteOntoADirectoryCopiesIntoIt() async {
        select("a.txt")
        await send(#selector(NSText.copy(_:)))
        select("src")
        await send(#selector(NSText.paste(_:)))
        #expect(await disk.log == ["copy /r/a.txt -> /r/src/a.txt"])
    }

    @Test func pasteOntoAFileTargetsItsDirectory() async {
        prompts.name = "a copy.txt"
        select("a.txt")
        await send(#selector(NSText.copy(_:)))
        select("b.txt")
        await send(#selector(NSText.paste(_:)))
        #expect(await disk.log == ["copy /r/a.txt -> /r/a copy.txt"])
    }

    @Test func filesCopiedInFinderArePastedIntoTheProject() async {
        pasteboard.clearContents()
        pasteboard.writeObjects([URL(fileURLWithPath: "/elsewhere/photo.png") as NSURL])
        await disk.put("/elsewhere/photo.png")
        select("src")
        await send(#selector(NSText.paste(_:)))
        #expect(await disk.log == ["copy /elsewhere/photo.png -> /r/src/photo.png"])
    }

    @Test func cutAndPasteMovesAndClearsTheCutMark() async {
        select("a.txt")
        await send(#selector(NSText.cut(_:)))
        select("src")
        await send(#selector(NSText.paste(_:)))
        #expect(await disk.log == ["move /r/a.txt -> /r/src/a.txt"])
        #expect(!(pasteboard.types ?? []).contains(.projectTreeCut))
        #expect(pasteboardPaths == ["/r/src/a.txt"])
    }

    @Test func aCutThatMovedNothingStaysACut() async {
        select("a.txt")
        await send(#selector(NSText.cut(_:)))
        select("b.txt")
        await send(#selector(NSText.paste(_:)))
        #expect(await disk.log.isEmpty)
        #expect((pasteboard.types ?? []).contains(.projectTreeCut))
    }

    // MARK: Диалоговые команды (D2)

    @Test func renameAction() async {
        prompts.name = "c.txt"
        select("a.txt")
        await send(#selector(ProjectTreeFileActions.renameTreeItem(_:)))
        #expect(await disk.log == ["move /r/a.txt -> /r/c.txt"])
    }

    @Test func moveAction() async {
        prompts.directory = "src"
        select("a.txt", "b.txt")
        await send(#selector(ProjectTreeFileActions.moveTreeItems(_:)))
        #expect(await disk.log == ["move /r/a.txt -> /r/src/a.txt", "move /r/b.txt -> /r/src/b.txt"])
    }

    @Test func copyToAction() async {
        prompts.copyRequest = CopyRequest(name: "z.txt", directory: "src")
        select("a.txt")
        await send(#selector(ProjectTreeFileActions.copyTreeItems(_:)))
        #expect(await disk.log == ["copy /r/a.txt -> /r/src/z.txt"])
    }

    @Test func theTreeShowsAndSelectsTheResult() async {
        prompts.name = "c.txt"
        select("a.txt")
        await send(#selector(ProjectTreeFileActions.renameTreeItem(_:)))
        let outline = view.outlineView
        let names = (0..<outline.numberOfRows).compactMap { (outline.item(atRow: $0) as? ProjectTreeNode)?.name }
        #expect(names == ["r", "src", "b.txt", "c.txt"])
        #expect(outline.selectedRowIndexes.compactMap { (outline.item(atRow: $0) as? ProjectTreeNode)?.path } == ["c.txt"])
    }

    // MARK: Delete (D6)

    @Test(arguments: [(UInt16(51), "\u{7f}", NSEvent.ModifierFlags()), (UInt16(117), "\u{F728}", NSEvent.ModifierFlags.function)])
    func deleteKeysAskAndTrash(_ keyCode: UInt16, _ characters: String, _ modifiers: NSEvent.ModifierFlags) async {
        select("a.txt", "b.txt")
        await pressKey(keyCode, characters, modifiers: modifiers)
        #expect(prompts.deletions.map(\.names) == [["a.txt", "b.txt"]])
        #expect(await disk.log == ["trash /r/a.txt", "trash /r/b.txt"])
    }

    @Test func refusedDeleteKeepsTheFiles() async {
        prompts.confirms = false
        select("a.txt")
        await pressKey(51, "\u{7f}")
        #expect(prompts.deletions.count == 1)
        #expect(await disk.log.isEmpty)
    }

    // MARK: Доступность (D1, D2)

    private func isEnabledInMainMenu(_ action: Selector) -> Bool {
        view.validateMenuItem(NSMenuItem(title: "", action: action, keyEquivalent: ""))
    }

    private var allActions: [Selector] {
        [
            #selector(NSText.copy(_:)), #selector(NSText.cut(_:)), #selector(NSText.paste(_:)),
            #selector(ProjectTreeFileActions.copyTreeItems(_:)), #selector(ProjectTreeFileActions.moveTreeItems(_:)),
            #selector(ProjectTreeFileActions.renameTreeItem(_:)), #selector(ProjectTreeFileActions.deleteTreeItems(_:)),
        ]
    }

    @Test func actionsAreEnabledWithFocusInTheTree() {
        pasteboard.clearContents()
        pasteboard.writeObjects([URL(fileURLWithPath: "/r/b.txt") as NSURL])
        select("a.txt")
        for action in allActions { #expect(isEnabledInMainMenu(action), "\(action)") }
    }

    @Test func actionsAreDisabledWithoutFocusInTheTree() {
        select("a.txt")
        window.makeFirstResponder(nil)
        for action in allActions { #expect(!isEnabledInMainMenu(action), "\(action)") }
    }

    @Test func renameNeedsExactlyOneItemAndNotTheRoot() {
        let rename = #selector(ProjectTreeFileActions.renameTreeItem(_:))
        select("a.txt", "b.txt")
        #expect(!isEnabledInMainMenu(rename))
        select("")
        #expect(!isEnabledInMainMenu(rename))
        #expect(!isEnabledInMainMenu(#selector(ProjectTreeFileActions.deleteTreeItems(_:))))
        #expect(!isEnabledInMainMenu(#selector(NSText.cut(_:))))
    }

    @Test func pasteNeedsFilesOnThePasteboard() {
        pasteboard.clearContents()
        pasteboard.setString("text", forType: .string)
        select("src")
        #expect(!isEnabledInMainMenu(#selector(NSText.paste(_:))))
    }

    @Test func nothingIsAvailableWithoutTheFileOperationsPort() {
        let project = ProjectLocation(path: "/r")
        let bare = ProjectContext(
            project: project, repository: nil,
            layout: ProjectLayout(project: project, panels: PanelRegistry.standard.panelIDsByZone, store: NoLayoutStore()))
        let other = ProjectTreeView(
            context: bare, tree: ProjectTree(root: RepositoryRoot(path: "/r"), listing: disk, ignore: NothingIgnored()))
        window.contentView = other
        window.makeFirstResponder(other.outlineView)
        let item = NSMenuItem(title: "", action: #selector(ProjectTreeFileActions.moveTreeItems(_:)), keyEquivalent: "")
        #expect(!other.validateMenuItem(item))
    }

    // MARK: Меню (D1)

    @Test func contextMenuListsTheFileOperations() {
        select("a.txt")
        let menu = NSMenu()
        view.menuNeedsUpdate(menu)
        let titles = menu.items.map(\.title)
        for title in ["Cut", "Copy", "Paste", "Copy…", "Move…", "Rename…", "Delete"] {
            #expect(titles.contains(title), "\(title)")
        }
    }

    @Test func commandsAreInTheMainMenuWithPhpStormShortcuts() throws {
        let registry = CommandRegistry.standard.registering(Command.projectTreeFileCommands)
        let controller = CommandController(registry: registry, keymap: .jetBrainsMacOS) {
            CommandContext(windows: nil, projectWindow: nil)
        }
        #expect(controller.catalog.issues.isEmpty)
        let items = controller.makeMainMenu(appName: "App").items.flatMap { $0.submenu?.items ?? [] }
        func item(_ id: CommandID) -> NSMenuItem? { items.first { $0.commandID == id } }
        func function(_ number: Int) -> String { String(Character(UnicodeScalar(NSF1FunctionKey + number - 1)!)) }
        let copy = try #require(item(.projectTreeCopyTo))
        #expect(copy.keyEquivalent == function(5) && copy.keyEquivalentModifierMask == [])
        #expect(copy.action == #selector(ProjectTreeFileActions.copyTreeItems(_:)))
        #expect(copy.menu?.title == "Refactor")
        let move = try #require(item(.projectTreeMove))
        #expect(move.keyEquivalent == function(6) && move.keyEquivalentModifierMask == [])
        let rename = try #require(item(.projectTreeRename))
        #expect(rename.keyEquivalent == function(6) && rename.keyEquivalentModifierMask == [.shift])
        let delete = try #require(item(.projectTreeDelete))
        #expect(delete.menu?.title == "Edit")
        // ⌫ у пункта меню глотал бы Backspace в редакторе и терминале: его ловит само дерево.
        #expect(delete.keyEquivalent == "")
    }
}

extension FakeDisk {
    fileprivate func put(_ path: String) { items[path] = .file }
}

@MainActor
@Suite struct TerminalFileActionKeysTests {
    private func key(_ code: UInt16, _ modifiers: NSEvent.ModifierFlags) -> NSEvent {
        NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers.union(.function), timestamp: 0,
            windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "",
            isARepeat: false, keyCode: code)!
    }

    @Test func theKeysOfTreeCommandsStayWithAFocusedTerminal() {
        #expect(TerminalPanelView.belongsToTerminal(key(96, [])))
        #expect(TerminalPanelView.belongsToTerminal(key(97, [])))
        #expect(TerminalPanelView.belongsToTerminal(key(97, .shift)))
    }

    @Test func otherKeysAreLeftToTheMenu() {
        #expect(!TerminalPanelView.belongsToTerminal(key(96, .command)))
        #expect(!TerminalPanelView.belongsToTerminal(key(97, .option)))
        #expect(!TerminalPanelView.belongsToTerminal(key(98, [])))
    }
}
