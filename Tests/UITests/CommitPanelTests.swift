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

    /// Файл записан на диск: git видит его изменённым.
    func markModified(_ path: RepoPath) {
        if !entries.contains(where: { $0.path == path }) { entries.append(StatusEntry(path: path, workTree: .modified)) }
    }
    func clearEntries() { entries = [] }
}

/// Файлы редактора на «диске» фейкового git: запись делает файл изменённым в status.
private struct DiskBackedFiles: TextFileAccess {
    let state: PanelGitState

    func read(_ path: RepoPath, maxBytes: Int) async throws(EditorFileError) -> FileReadResult {
        .content(Array("base".utf8))
    }

    func write(_ bytes: [UInt8], to path: RepoPath) async throws(EditorFileError) {
        await state.markModified(path)
    }
}

/// git для панели: status из списка, коммит набора убирает файлы из status.
private struct PanelGit: GitClient {
    let state: PanelGitState

    init(state: PanelGitState = PanelGitState()) { self.state = state }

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

    @Test func diffWindowStepsToNeighborFilesOfTheTreeAndSelectsThem() async throws {
        let (_, panel, _) = await makePanel()
        let outline = outline(panel)
        outline.selectRowIndexes(IndexSet(integer: 2), byExtendingSelection: false)  // src/a.txt
        panel.showDiff(nil)
        let window = try #require(panel.diffWindowController)
        defer { window.close() }
        let navigation = try #require(window.viewer.view.fileNavigation)
        #expect(window.shownPath == "src/a.txt")
        #expect(navigation.neighborName(.backward) == nil)
        #expect(navigation.neighborName(.forward) == "b.txt")
        navigation.open(.forward)
        #expect(window.shownPath == "src/b.txt")
        #expect(outline.selectedRow == 3)
        // Строки групп не файлы: следующий после b.txt — notes.txt.
        #expect(navigation.neighborName(.forward) == "notes.txt")
        navigation.open(.forward)
        #expect(window.shownPath == "notes.txt")
        #expect(outline.selectedRow == 5)
        #expect(navigation.neighborName(.forward) == nil)
        navigation.open(.backward)
        #expect(window.shownPath == "src/b.txt")
    }

    @Test func messageFieldHasNoFocusRing() async {
        let (_, panel, _) = await makePanel()
        #expect(!panel.descendants(of: CommitMessageTextView.self).isEmpty)
        #expect(panel.inputViewsWithFocusRing().isEmpty)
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

    /// Кнопки панели без названия (значки, флажки строк дерева) — с подсказкой и названием для VoiceOver.
    @Test func textlessButtonsHaveTooltipsAndLabels() async {
        let (_, panel, _) = await makePanel()
        let outline = outline(panel)
        // Строки создаются лениво: материализуем все, чтобы флажки попали в иерархию.
        for row in 0..<outline.numberOfRows { _ = outline.view(atColumn: 0, row: row, makeIfNecessary: true) }
        let buttons = ButtonTooltipAudit.textlessButtons(in: panel)
        #expect(buttons.count >= 5 + 1 + outline.numberOfRows)
        #expect(ButtonTooltipAudit.violations(in: panel) == [])
        // Все значки панели подсвечиваются под курсором; флажки строк — нет.
        #expect(ButtonTooltipAudit.iconButtons(in: panel).count == 6)
        #expect(ButtonTooltipAudit.hoverViolations(in: panel) == [])
        let toolbar = buttons.compactMap(\.toolTip).filter { !$0.contains("Include") }
        #expect(toolbar == [
            "Refresh", "Rollback… (⌥⌘Z)", "Show Diff (⌘D)", "Expand All", "Collapse All", "Commit Message History",
        ])
        let cell = outline.view(atColumn: 0, row: 2, makeIfNecessary: true) as! ChangeTreeCellView
        #expect(cell.checkbox.toolTip == "Include in Commit")
        #expect(cell.checkbox.accessibilityLabel() == "Include in Commit")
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

    private func arrowEvent(keyCode: UInt16, modifiers: NSEvent.ModifierFlags = []) -> NSEvent {
        let characters = keyCode == 123 ? "\u{F702}" : "\u{F703}"
        return NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers.union([.numericPad, .function]), timestamp: 0,
            windowNumber: 0, context: nil, characters: characters, charactersIgnoringModifiers: characters,
            isARepeat: false, keyCode: keyCode)!
    }

    private func arrow(_ outline: NSOutlineView, keyCode: UInt16) {
        outline.keyDown(with: arrowEvent(keyCode: keyCode))
    }

    @Test func arrowsWalkTheChangeTreeLikeJetBrains() async {
        let (_, panel, window) = await makePanel()
        defer { window.close() }
        let outline = outline(panel)
        outline.selectRowIndexes(IndexSet(integer: 2), byExtendingSelection: false)  // src/a.txt
        var selectionChanges = 0
        let observer = NotificationCenter.default.addObserver(
            forName: NSOutlineView.selectionDidChangeNotification, object: outline, queue: nil
        ) { _ in MainActor.assumeIsolated { selectionChanges += 1 } }
        defer { NotificationCenter.default.removeObserver(observer) }

        arrow(outline, keyCode: 124)
        #expect(outline.selectedRowIndexes == [3], "→ на файле — следующая строка, как ↓")
        outline.selectRowIndexes(IndexSet(integer: 2), byExtendingSelection: false)
        selectionChanges = 0
        arrow(outline, keyCode: 123)
        #expect(outline.selectedRowIndexes == [1], "← на файле — родитель")
        #expect(selectionChanges == 1, "переход — обычная смена выделения, как ↓")
        arrow(outline, keyCode: 123)
        #expect(titles(outline) == ["Changes", "src", "Unversioned Files", "notes.txt"])
        #expect(outline.selectedRowIndexes == [1])
        arrow(outline, keyCode: 123)
        #expect(outline.selectedRowIndexes == [0])
        arrow(outline, keyCode: 124)
        #expect(outline.selectedRowIndexes == [1], "→ на раскрытой группе — первый ребёнок")
        arrow(outline, keyCode: 124)
        #expect(titles(outline) == ["Changes", "src", "a.txt", "b.txt", "Unversioned Files", "notes.txt"])
        #expect(outline.selectedRowIndexes == [1], "→ на свёрнутом только раскрывает")
        arrow(outline, keyCode: 124)
        #expect(outline.selectedRowIndexes == [2])

        outline.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        arrow(outline, keyCode: 123)
        #expect(!outline.isItemExpanded(outline.item(atRow: 0)))
        arrow(outline, keyCode: 123)
        #expect(outline.selectedRowIndexes == [0], "верхний уровень — ничего")
    }

    @Test func changeTreeArrowRuleNeedsSingleSelectionAndNoModifiers() async {
        let (_, panel, window) = await makePanel()
        defer { window.close() }
        let outline = outline(panel)
        outline.selectRowIndexes(IndexSet([2, 3]), byExtendingSelection: false)
        arrow(outline, keyCode: 123)
        #expect(outline.selectedRowIndexes == [2, 3])
        outline.selectRowIndexes(IndexSet(integer: 2), byExtendingSelection: false)
        for modifiers: NSEvent.ModifierFlags in [.command, .option, .shift, .control] {
            #expect(!outline.handleTreeArrow(arrowEvent(keyCode: 123, modifiers: modifiers)))
        }
        #expect(outline.selectedRowIndexes == [2])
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

        var pushRequests = 0
        panel.onPushRequested = { pushRequests += 1 }
        panel.performCommit(push: true)
        for _ in 0..<50 where pushRequests == 0 { await settle() }
        let commits = await git.state.commits
        #expect(commits.map(\.0.paths) == [["src/a.txt", "src/b.txt"]])
        // Commit and Push только коммитит и просит окно Push Commits: сам push — в нём.
        #expect(pushRequests == 1)
        #expect(await git.state.pushes.isEmpty)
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

    /// Баг «дерево обрезано»: разделитель-NSBox без высоты забирал всё свободное место, дерево
    /// сжималось до минимума. Дерево занимает свободную высоту, разделитель — 1 pt, ничего не перекрывается.
    @Test func treeTakesFreeHeightAndNothingOverlapsIt() async {
        let (_, panel, window) = await makePanel()
        for height in [640.0, 900.0, 500.0] {
            window.setContentSize(NSSize(width: 360, height: height))
            panel.layoutSubtreeIfNeeded()
            let tree = panel.descendants(of: NSScrollView.self).first { $0.documentView is ChangeOutlineView }!
            let separator = panel.descendants(of: NSBox.self).first!
            let bottom = panel.subviews.first { $0 is NSStackView && $0.frame.minY == 0 }!
            // Рамка NSBox-разделителя чуть шире линии (отступы), но не растягивается.
            #expect(separator.frame.height <= 6)
            #expect(tree.frame.height >= height - 28 - bottom.frame.height - 6)
            #expect(tree.frame.minY >= separator.frame.minY)
            #expect(tree.frame.height >= 80)
            #expect(tree.frame.maxY <= panel.bounds.maxY)
        }
    }

    /// Баг «⌘K открывает пустую панель»: правка есть только в буфере редактора, на диске её нет,
    /// поэтому git её не видит. ⌘K сохраняет несохранённые правки (как PhpStorm) — файл появляется в панели.
    @Test func commitCommandSavesUnsavedEditsSoTheFileAppearsInTheTree() async throws {
        let state = PanelGitState()
        await state.clearEntries()
        let environment = ProjectWindowEnvironment(
            panels: PanelRegistry.standard.registering([.commitPanel(historyStore: InMemoryCommitMessageHistoryStore())]),
            layoutStore: NoLayoutStore(),
            makeRepository: { project in Repository(root: RepositoryRoot(path: project.path), git: PanelGit(state: state)) },
            makeEditor: { _, repository in EditorSession(files: DiskBackedFiles(state: state), baseline: repository?.reader) })
        let controller = MainWindowController(project: ProjectLocation(path: "/tmp/commit-unsaved"), environment: environment)
        controller.window?.setFrameAutosaveName("")
        defer { controller.close() }
        await controller.context.repository?.refresh()
        let editor = controller.context.editor
        await editor.open("edited.txt")
        let document = try #require(editor.selected)
        document.textSource = { "edited in the editor" }
        editor.markEdited("edited.txt")
        #expect(editor.hasUnsavedChanges)

        controller.showCommitPanel(nil)
        var panel: CommitPanelView?
        for _ in 0..<100 where panel?.workflow.tree.isEmpty != false {
            await settle()
            panel = controller.window?.contentView?.descendants(of: CommitPanelView.self).first
        }
        let shown = try #require(panel)
        #expect(!editor.hasUnsavedChanges)
        #expect(shown.workflow.tree.flatMap(\.files) == ["edited.txt"])
        #expect(titles(outline(shown)) == ["Changes", "edited.txt"])
    }

    private func unsavedEditController(idleDelay: Duration) async -> (MainWindowController, PanelGitState) {
        let state = PanelGitState()
        await state.clearEntries()
        var environment = ProjectWindowEnvironment(
            panels: PanelRegistry.standard.registering([.commitPanel(historyStore: InMemoryCommitMessageHistoryStore())]),
            layoutStore: NoLayoutStore(),
            makeRepository: { project in Repository(root: RepositoryRoot(path: project.path), git: PanelGit(state: state)) },
            makeEditor: { _, repository in EditorSession(files: DiskBackedFiles(state: state), baseline: repository?.reader) })
        environment.autosaveIdleDelay = idleDelay
        let controller = MainWindowController(project: ProjectLocation(path: "/tmp/commit-autosave"), environment: environment)
        controller.window?.setFrameAutosaveName("")
        await controller.context.repository?.refresh()
        return (controller, state)
    }

    private func openPanel(_ controller: MainWindowController) async throws -> CommitPanelView {
        controller.context.layout.showPanel(.commit)
        var panel: CommitPanelView?
        for _ in 0..<100 where panel == nil {
            await settle()
            panel = controller.window?.contentView?.descendants(of: CommitPanelView.self).first
        }
        return try #require(panel)
    }

    private func waitForTree(_ panel: CommitPanelView) async {
        for _ in 0..<2000 where panel.workflow.tree.isEmpty {
            try? await Task.sleep(for: .milliseconds(1))
        }
        await settle()
    }

    /// Готово по задаче автосохранения: панель коммита уже открыта, правка в редакторе
    /// после паузы в наборе появляется в ней без ⌘S. Пока изменений нет — «No changes».
    @Test func editWithPanelOpenAppearsAfterTypingPauseWithoutSave() async throws {
        let (controller, _) = await unsavedEditController(idleDelay: .milliseconds(10))
        defer { controller.close() }
        let panel = try await openPanel(controller)
        await settle()
        #expect(panel.workflow.tree.isEmpty)
        #expect(!panel.emptyLabel.isHidden)
        #expect(panel.emptyLabel.stringValue == "No changes")

        let editor = controller.context.editor
        await editor.open("edited.txt")
        try #require(editor.selected).textSource = { "edited in the editor" }
        editor.markEdited("edited.txt")

        await waitForTree(panel)
        #expect(!editor.hasUnsavedChanges)
        #expect(panel.workflow.tree.flatMap(\.files) == ["edited.txt"])
        #expect(titles(outline(panel)) == ["Changes", "edited.txt"])
        #expect(panel.emptyLabel.isHidden)
    }

    /// Окно потеряло фокус (переключение в другое приложение) — правки сохраняются сразу.
    @Test func windowLosingFocusSavesEdits() async throws {
        let (controller, _) = await unsavedEditController(idleDelay: .seconds(3600))
        defer { controller.close() }
        let panel = try await openPanel(controller)
        let editor = controller.context.editor
        await editor.open("edited.txt")
        try #require(editor.selected).textSource = { "edited in the editor" }
        editor.markEdited("edited.txt")

        controller.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification))
        await waitForTree(panel)
        #expect(!editor.hasUnsavedChanges)
        #expect(panel.workflow.tree.flatMap(\.files) == ["edited.txt"])
    }
}

extension NSView {
    fileprivate func descendants<T: NSView>(of type: T.Type) -> [T] {
        subviews.flatMap { (($0 as? T).map { [$0] } ?? []) + $0.descendants(of: type) }
    }
}

@MainActor
@Suite struct CommitPlaceholderTests {
    @Test func placeholderStartsWhereTypedTextStarts() throws {
        let view = CommitMessageTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 110))
        view.font = .systemFont(ofSize: 13)
        view.textContainerInset = NSSize(width: 4, height: 6)
        view.string = "x"
        let layout = try #require(view.layoutManager)
        let container = try #require(view.textContainer)
        layout.ensureLayout(for: container)
        let glyphRect = layout.boundingRect(forGlyphRange: NSRange(location: 0, length: 1), in: container)
        let origin = view.placeholderOrigin
        #expect(origin.x == glyphRect.minX + view.textContainerOrigin.x)
        #expect(origin.y == glyphRect.minY + view.textContainerOrigin.y)
        #expect(view.placeholderAttributes[.font] as? NSFont == view.font)
    }
}
