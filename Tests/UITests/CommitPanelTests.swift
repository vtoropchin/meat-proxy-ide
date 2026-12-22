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
    /// В начало файлов добавлена строка: номера строк диффа сдвинуты.
    var isShifted = false
    func shift() { isShifted = true }
    /// Правка в конце файлов (второй блок) откачена.
    var isTailReverted = false
    func revertTail() { isTailReverted = true }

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
    /// Два блока: замена строки b и добавление f.
    func diff(_ target: DiffTarget, paths: [RepoPath], contextLines: Int) async throws -> [FileDiff] {
        let top = await state.isShifted ? [DiffLine(.context, "top")] : []
        let tail = await state.isTailReverted ? [] : [DiffLine(.added, "f")]
        return paths.map { path in
            FileDiff(
                oldPath: path, newPath: path, change: .modified, oldMode: "100644", newMode: "100644",
                hunks: [DiffHunk(oldStart: 1, oldCount: 5 + top.count, newStart: 1, newCount: 5 + tail.count + top.count, lines: top + [
                    DiffLine(.context, "a"), DiffLine(.removed, "b"), DiffLine(.added, "B"), DiffLine(.context, "c"),
                    DiffLine(.context, "d"), DiffLine(.context, "e"),
                ] + tail)])
        }
    }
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

    /// Панель в окне и контекст, дифф которого она открывает.
    private func makePanel() async throws -> (PanelGit, CommitPanelView, NSWindow, ProjectContext) {
        let git = PanelGit()
        let project = ProjectLocation(path: "/tmp/commit-panel")
        let repository = Repository(root: RepositoryRoot(path: project.path), git: git)
        await repository.refresh()
        let context = ProjectContext(
            project: project, repository: repository,
            layout: ProjectLayout(project: project, panels: PanelRegistry.standard.panelIDsByZone, store: NoLayoutStore()))
        let panel = CommitPanelView(workflow: try #require(context.commitWorkflow), context: context)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 360, height: 640), styleMask: [.titled], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = panel
        panel.layoutSubtreeIfNeeded()
        return (git, panel, window, context)
    }

    private func pause() async throws { try await Task.sleep(for: .milliseconds(100)) }

    /// Таблица списка файлов (SwiftUI `List`), когда в ней `rows` строк.
    private func list(_ panel: CommitPanelView, rows: Int) async throws -> NSTableView {
        for _ in 0..<200 {
            panel.layoutSubtreeIfNeeded()
            if let table = panel.descendants(of: NSTableView.self).first, table.numberOfRows == rows { return table }
            try await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("список файлов не построен")
        throw CancellationError()
    }

    private func checkboxes(_ panel: CommitPanelView) -> [NSButton] {
        panel.descendants(of: NSButton.self).filter { $0.toolTip == "Include in Commit" }
            .sorted { $0.convert($0.bounds, to: nil).midY > $1.convert($1.bounds, to: nil).midY }
    }

    private func press(_ characters: String, keyCode: UInt16, in window: NSWindow) async throws {
        window.sendEvent(try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
            context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false,
            keyCode: keyCode)))
        try await pause()
    }

    // MARK: Список и дифф в главном окне

    @Test func selectingAFileOpensItsDiffInTheMainWindowTab() async throws {
        let (_, panel, window, context) = try await makePanel()
        defer { window.close() }
        let list = try await list(panel, rows: 6)
        #expect(context.editor.diff == nil)
        window.makeFirstResponder(list)
        list.selectRowIndexes([1], byExtendingSelection: false)
        try await pause()
        #expect(context.editor.diff == nil, "каталог дифф не открывает")
        list.selectRowIndexes([2], byExtendingSelection: false)
        try await pause()
        #expect(context.editor.diff == .localChanges("src/a.txt"))
        #expect(context.editor.diffFocusRequests == 0 && window.firstResponder === list, "фокус остаётся в списке")
        list.selectRowIndexes([2, 3], byExtendingSelection: false)
        try await pause()
        #expect(panel.workflow.files.selectedFiles == ["src/a.txt", "src/b.txt"])
        #expect(context.editor.diff == .localChanges("src/a.txt"), "несколько строк дифф не меняют")
        list.selectRowIndexes([3], byExtendingSelection: false)
        try await pause()
        panel.showDiff(nil)
        #expect(context.editor.diff == .localChanges("src/b.txt") && context.editor.diffFocusRequests == 1)
        #expect(context.editor.tabs == [.diff], "одна вкладка")
    }

    @Test func diffTabStepsToNeighborFilesOfTheListAndSelectsThem() async throws {
        let (_, panel, window, context) = try await makePanel()
        defer { window.close() }
        panel.openDiff("src/b.txt")
        // Строки групп не файлы: следующий после b.txt — notes.txt.
        let navigation = try #require(context.diffNavigation(for: .localChanges("src/b.txt")))
        #expect(navigation.neighborName(.backward) == "a.txt" && navigation.neighborName(.forward) == "notes.txt")
        navigation.open(.forward)
        #expect(context.editor.diff == .localChanges("notes.txt"))
        #expect(panel.workflow.files.selectedRow == .file("notes.txt"))
        #expect(context.diffNavigation(for: .localChanges("notes.txt"))?.neighborName(.forward) == nil)
    }

    @Test func modeButtonIsSharedAndFlatListKeepsCheckboxes() async throws {
        let (_, panel, window, context) = try await makePanel()
        defer { window.close() }
        _ = try await list(panel, rows: 6)
        #expect(panel.workflow.files.mode === context.commitFileListMode)
        context.commitFileListMode.toggle()
        _ = try await list(panel, rows: 5)
        try await pause()
        #expect(checkboxes(panel).map(\.state) == [.on, .on, .on, .off, .off])
    }

    /// Флажки списка и блоков диффа — один выбор в обе стороны.
    @Test func diffTabAndListShareTheSelection() async throws {
        let (_, _, panelWindow, context) = try await makePanel()
        defer { panelWindow.close() }
        let workflow = try #require(context.commitWorkflow)
        let reader = try #require(context.repository?.reader)
        let container = EditorPanesContainer(session: context.editor, reader: reader, commitWorkflow: workflow)
        context.openDiff(.localChanges("src/a.txt"))
        await settle()
        let viewer = try #require(container.diffPane).viewer
        await viewer.waitUntilLoaded()
        let document = try #require(viewer.view.document)
        #expect(viewer.view.isSelectionEnabled && viewer.view.selection == .all(in: document))

        var partial = DiffSelection.all(in: document)
        partial.toggle(block: 0, in: document)
        viewer.view.selection = partial
        viewer.view.onSelectionChange?(partial)
        #expect(workflow.state(of: .file("src/a.txt")) == .mixed)
        await settle()
        #expect(viewer.view.selection == partial)

        workflow.setIncluded(["src/a.txt"], false)
        await settle()
        #expect(viewer.view.selection.isEmpty, "флажок файла снят в списке")
        // Перечитывание репозитория выбор не возвращает.
        await context.repository?.refresh()
        await settle()
        await viewer.waitUntilLoaded()
        #expect(workflow.state(of: .file("src/a.txt")) == .off)

        // Флажок переключён, пока дифф другого файла читается.
        context.openDiff(.localChanges("src/b.txt"))
        await settle()
        workflow.setIncluded(["src/b.txt"], false)
        await viewer.waitUntilLoaded()
        await settle()
        #expect(workflow.state(of: .file("src/b.txt")) == .off && viewer.view.selection.isEmpty)
    }

    /// Репозиторий обновился, пока дифф читается: снятый файл и часть строк остаются как выбраны.
    @Test func reloadDuringLoadingKeepsTheSelection() async throws {
        let (_, _, window, context) = try await makePanel()
        defer { window.close() }
        let workflow = try #require(context.commitWorkflow)
        let pane = DiffPane(reader: try #require(context.repository?.reader), workflow: workflow)
        workflow.setIncluded(["src/a.txt"], false)
        pane.show(.localChanges("src/a.txt"))
        pane.viewer.reload()
        await pane.viewer.waitUntilLoaded()
        #expect(workflow.state(of: .file("src/a.txt")) == .off && pane.viewer.view.selection.isEmpty)

        let document = try #require(pane.viewer.view.document)
        let partial = DiffSelection(lines: Set(document.blocks[1].lines))
        workflow.applyDiffSelection(.lines(partial), document: document, for: "src/b.txt")
        pane.show(.localChanges("src/b.txt"))
        pane.viewer.reload()
        await pane.viewer.waitUntilLoaded()
        #expect(workflow.state(of: .file("src/b.txt")) == .mixed && pane.viewer.view.selection == partial)
    }

    /// Файл изменился после частичного выбора: выбраны те же блоки, а не те же номера строк.
    @Test func partialSelectionFollowsTheBlocksWhenTheFileChanges() async throws {
        let (git, _, window, context) = try await makePanel()
        defer { window.close() }
        let workflow = try #require(context.commitWorkflow)
        let repository = try #require(context.repository)
        let pane = DiffPane(reader: repository.reader, workflow: workflow)
        pane.show(.localChanges("src/a.txt"))
        await pane.viewer.waitUntilLoaded()
        let old = try #require(pane.viewer.view.document)
        let partial = DiffSelection(lines: Set(old.blocks[1].lines))
        pane.viewer.view.selection = partial
        pane.viewer.view.onSelectionChange?(partial)

        // Другой файл в той же вкладке, правка первого, возврат к нему.
        pane.show(.localChanges("src/b.txt"))
        await pane.viewer.waitUntilLoaded()
        await git.state.shift()
        pane.show(.localChanges("src/a.txt"))
        await pane.viewer.waitUntilLoaded()
        let new = try #require(pane.viewer.view.document)
        #expect(new != old)
        #expect(pane.viewer.view.selection == DiffSelection(lines: Set(new.blocks[1].lines)))

        // Коммит перечитал файл раньше вкладки: выбор по новому документу, показан ещё старый.
        let stale = DiffPane(reader: PanelGit(), workflow: workflow)
        stale.show(.localChanges("src/a.txt"))
        await stale.viewer.waitUntilLoaded()
        workflow.applyDiffSelection(
            .lines(DiffSelection(lines: Set(new.blocks[1].lines))), document: new, for: "src/a.txt")
        stale.show(.localChanges("src/a.txt"))
        #expect(stale.viewer.view.selection == partial)
        #expect(workflow.inclusion.partial["src/a.txt"]?.document == new, "показ модель не меняет")
    }

    /// Блок откатили в редакторе: снятый — файл выбран целиком, выбранный — файл выключен.
    @Test func fileCheckboxFollowsTheReloadedDiff() async throws {
        let (git, _, window, context) = try await makePanel()
        defer { window.close() }
        let workflow = try #require(context.commitWorkflow)
        let pane = DiffPane(reader: try #require(context.repository?.reader), workflow: workflow)
        pane.show(.localChanges("src/a.txt"))
        await pane.viewer.waitUntilLoaded()
        let document = try #require(pane.viewer.view.document)
        for (path, block) in [("src/a.txt", 0), ("src/b.txt", 1)] as [(RepoPath, Int)] {
            workflow.applyDiffSelection(
                .lines(DiffSelection(lines: Set(document.blocks[block].lines))), document: document, for: path)
            #expect(workflow.state(of: .file(path)) == .mixed)
        }
        await git.state.revertTail()
        pane.viewer.reload()
        await pane.viewer.waitUntilLoaded()
        #expect(workflow.state(of: .file("src/a.txt")) == .on)
        pane.show(.localChanges("src/b.txt"))
        await pane.viewer.waitUntilLoaded()
        #expect(workflow.state(of: .file("src/b.txt")) == .off)
    }

    @Test func messageFieldHasNoFocusRing() async throws {
        let (_, panel, _, _) = try await makePanel()
        #expect(!panel.descendants(of: CommitMessageTextView.self).isEmpty)
        #expect(panel.inputViewsWithFocusRing().isEmpty)
    }

    @Test func showsExpandedTreeWithDefaultSelection() async throws {
        let (_, panel, window, _) = try await makePanel()
        defer { window.close() }
        _ = try await list(panel, rows: 6)
        #expect(panel.workflow.files.rows.map(\.id) == [
            .group(.changes), .directory("src", group: .changes), .file("src/a.txt"), .file("src/b.txt"),
            .group(.unversioned), .file("notes.txt"),
        ])
        #expect(checkboxes(panel).map(\.state) == [.on, .on, .on, .on, .off, .off])
    }

    /// Кнопки панели без названия (значки, флажки строк дерева) — с подсказкой и названием для VoiceOver.
    @Test func textlessButtonsHaveTooltipsAndLabels() async throws {
        let (_, panel, _, _) = try await makePanel()
        _ = try await list(panel, rows: 6)
        let buttons = ButtonTooltipAudit.textlessButtons(in: panel)
        #expect(buttons.count >= 5 + 1 + 6)
        #expect(ButtonTooltipAudit.violations(in: panel) == [])
        // Все значки панели подсвечиваются под курсором; флажки строк — нет.
        #expect(ButtonTooltipAudit.iconButtons(in: panel).count == 6)
        #expect(ButtonTooltipAudit.hoverViolations(in: panel) == [])
        let toolbar = buttons.compactMap(\.toolTip).filter { !$0.contains("Include") }
        #expect(toolbar == [
            "Refresh", "Rollback… (⌥⌘Z)", "Show Diff (⌘D)", "Expand All", "Collapse All", "Commit Message History",
        ])
        #expect(checkboxes(panel).allSatisfy { $0.accessibilityLabel() == "Include in Commit" })
    }

    @Test func checkboxAndSpaceToggleInclusion() async throws {
        let (_, panel, window, _) = try await makePanel()
        defer { window.close() }
        let list = try await list(panel, rows: 6)
        checkboxes(panel)[2].performClick(nil)
        #expect(panel.workflow.inclusion.included == ["src/b.txt"])
        try await pause()
        #expect(checkboxes(panel).map(\.state) == [.mixed, .mixed, .off, .on, .off, .off])

        window.makeFirstResponder(list)
        list.selectRowIndexes([5], byExtendingSelection: false)
        try await pause()
        try await press(" ", keyCode: 49, in: window)
        #expect(panel.workflow.inclusion.included == ["src/b.txt", "notes.txt"])
        list.selectRowIndexes([2, 5], byExtendingSelection: false)
        try await pause()
        try await press(" ", keyCode: 49, in: window)
        #expect(panel.workflow.inclusion.included == ["src/a.txt", "src/b.txt", "notes.txt"], "пробел — все выделенные")
    }

    @Test func arrowsFoldGroupsAndDirectories() async throws {
        let (_, panel, window, _) = try await makePanel()
        defer { window.close() }
        let table = try await list(panel, rows: 6)
        window.makeFirstResponder(table)
        table.selectRowIndexes([2], byExtendingSelection: false)
        try await pause()
        let left = "\u{F702}"
        try await press(left, keyCode: 123, in: window)
        #expect(panel.workflow.files.selectedRow == .directory("src", group: .changes), "← на файле — родитель")
        try await press(left, keyCode: 123, in: window)
        _ = try await list(panel, rows: 4)
        try await press(left, keyCode: 123, in: window)
        #expect(panel.workflow.files.selectedRow == .group(.changes))
        try await press(left, keyCode: 123, in: window)
        _ = try await list(panel, rows: 3)
    }

    @Test func contextMenuActsOnTheClickedRows() async throws {
        let (_, panel, window, context) = try await makePanel()
        defer { window.close() }
        let items = panel.menuItems(for: [.directory("src", group: .changes)])
        #expect(items.map(\.title) == ["Show Diff", "Include in Commit", "Exclude from Commit", "Rollback…", "Refresh"])
        #expect(items.map(\.isEnabled) == [false, true, true, true, true], "у каталога диффа нет")
        items[2].action()
        #expect(panel.workflow.inclusion.included.isEmpty)
        panel.menuItems(for: [.file("notes.txt")])[0].action()
        #expect(context.editor.diff == .localChanges("notes.txt"))
    }

    @Test func messageEnablesCommitAndCommitAndPushRuns() async throws {
        let (git, panel, _, _) = try await makePanel()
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
        #expect(panel.workflow.files.rows.map(\.id) == [.group(.unversioned), .file("notes.txt")])
    }

    @Test func commitCommandOpensPanelAndFocusesMessage() async {
        let environment = ProjectWindowEnvironment(
            panels: PanelRegistry.standard.registering([.commitPanel]),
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
    @Test func treeTakesFreeHeightAndNothingOverlapsIt() async throws {
        let (_, panel, window, _) = try await makePanel()
        _ = try await list(panel, rows: 6)
        for height in [640.0, 900.0, 500.0] {
            window.setContentSize(NSSize(width: 360, height: height))
            panel.layoutSubtreeIfNeeded()
            let tree = try #require(panel.descendants(of: NSTableView.self).first?.enclosingScrollView)
            let treeFrame = tree.convert(tree.bounds, to: panel)
            let separator = panel.descendants(of: NSBox.self).first!
            let bottom = panel.subviews.first { $0 is NSStackView && $0.frame.minY == 0 }!
            // Рамка NSBox-разделителя чуть шире линии (отступы), но не растягивается.
            #expect(separator.frame.height <= 6)
            #expect(treeFrame.height >= height - 28 - bottom.frame.height - 6)
            #expect(treeFrame.minY >= separator.frame.minY)
            #expect(treeFrame.height >= 80)
            #expect(treeFrame.maxY <= panel.bounds.maxY)
        }
    }

    /// Баг «⌘K открывает пустую панель»: правка есть только в буфере редактора, на диске её нет,
    /// поэтому git её не видит. ⌘K сохраняет несохранённые правки (как PhpStorm) — файл появляется в панели.
    @Test func commitCommandSavesUnsavedEditsSoTheFileAppearsInTheTree() async throws {
        let state = PanelGitState()
        await state.clearEntries()
        let environment = ProjectWindowEnvironment(
            panels: PanelRegistry.standard.registering([.commitPanel]),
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
        for _ in 0..<100 where panel?.workflow.files.sections.isEmpty != false {
            await settle()
            panel = controller.window?.contentView?.descendants(of: CommitPanelView.self).first
        }
        let shown = try #require(panel)
        #expect(!editor.hasUnsavedChanges)
        #expect(shown.workflow.files.files?.map(\.path) == ["edited.txt"])
    }

    private func unsavedEditController(idleDelay: Duration) async -> (MainWindowController, PanelGitState) {
        let state = PanelGitState()
        await state.clearEntries()
        var environment = ProjectWindowEnvironment(
            panels: PanelRegistry.standard.registering([.commitPanel]),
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
        for _ in 0..<2000 where panel.workflow.files.sections.isEmpty {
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
        #expect(panel.workflow.files.sections.isEmpty)
        #expect(!panel.emptyLabel.isHidden)
        #expect(panel.emptyLabel.stringValue == "No changes")

        let editor = controller.context.editor
        await editor.open("edited.txt")
        try #require(editor.selected).textSource = { "edited in the editor" }
        editor.markEdited("edited.txt")

        await waitForTree(panel)
        #expect(!editor.hasUnsavedChanges)
        #expect(panel.workflow.files.files?.map(\.path) == ["edited.txt"])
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
        #expect(panel.workflow.files.files?.map(\.path) == ["edited.txt"])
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
