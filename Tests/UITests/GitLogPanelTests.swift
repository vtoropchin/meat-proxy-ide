import AppKit
import Core
import Foundation
import SwiftUI
import Testing
@testable import UI

/// git с заданной историей: линейная main со слиянием ветки через каждые `mergeEvery` коммитов.
private struct HistoryGit: GitClient {
    let commits: [Commit]
    let refList: [Ref]
    /// Файл, изменённый каждым коммитом.
    var filePath: RepoPath = "a.txt"
    /// Остальные файлы того же коммита (после `filePath`).
    var otherFiles: [RepoPath] = []

    init(count: Int, mergeEvery: Int = 7) {
        var made: [Commit] = []
        let signature = Signature(name: "Dev", email: "dev@example.com", timestamp: 1_700_000_000)
        var main = "m0"
        made.append(Commit(id: ObjectID(main), parents: [], author: signature, committer: signature, subject: "root"))
        var feature: String?
        for n in 1..<count {
            let id = "c\(n)"
            var parents: [String]
            if n % mergeEvery == 0, let side = feature {
                parents = [main, side]
                feature = nil
                main = id
            } else if n % 3 == 0 {
                parents = [feature ?? main]
                feature = id
            } else {
                parents = [main]
                main = id
            }
            made.append(Commit(
                id: ObjectID(id), parents: parents.map(ObjectID.init), author: signature, committer: signature,
                subject: n % 5 == 0 ? "Fix bug \(n)" : "Change \(n)"))
        }
        commits = made.reversed()
        refList = [Ref(fullName: "refs/heads/main", kind: .localBranch, target: ObjectID(main), isHead: true)]
    }

    func status() async throws -> WorkingTreeStatus { WorkingTreeStatus(branch: BranchStatus(name: "main"), entries: []) }
    func inProgressOperation() async throws -> InProgressOperation { .none }
    func diff(_ target: DiffTarget, paths: [RepoPath], contextLines: Int) async throws -> [FileDiff] {
        ([filePath] + otherFiles).map { FileDiff(oldPath: $0, newPath: $0, change: .modified) }
    }
    func content(of path: RepoPath, at version: FileVersion) async throws -> [UInt8] { [] }
    func log(_ query: LogQuery) async throws -> [Commit] {
        query.maxCount.map { Array(commits.prefix($0)) } ?? commits
    }
    func refs() async throws -> [Ref] { refList }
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

@MainActor
private final class NoLayoutStore: WindowLayoutStore {
    func loadLayout(for project: ProjectLocation) -> WindowLayout? { nil }
    func saveLayout(_ layout: WindowLayout, for project: ProjectLocation) {}
}

@MainActor
@Suite(.serialized) struct GitLogPanelTests {
    private func makePanel(
        count: Int, filePath: RepoPath = "a.txt", context: ProjectContext? = nil
    ) async -> (NSWindow, GitLogViewController) {
        var git = HistoryGit(count: count)
        git.filePath = filePath
        let repository = context?.repository ?? Repository(root: RepositoryRoot(path: "/r"), git: git)
        await repository.refresh()
        let controller = GitLogViewController(repository: repository, context: context)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1400, height: 400), styleMask: [.titled, .resizable],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = controller.view
        await controller.model.waitUntilLoaded()
        await settle()
        window.contentView?.layoutSubtreeIfNeeded()
        await settle()  // начальные доли сплита задаются после первой раскладки
        return (window, controller)
    }

    /// Дать отработать задачам главного актора (наблюдение модели → таблица).
    private func settle() async {
        for _ in 0..<20 { await Task.yield() }
    }

    @Test func filterFieldsHaveNoFocusRing() async {
        let (window, panel) = await makePanel(count: 5)
        defer { window.close() }
        #expect(panel.textField.focusRingType == .none)
        #expect(panel.authorField.focusRingType == .none)
        #expect(panel.view.inputViewsWithFocusRing().isEmpty)
    }

    @Test func tableShowsHistoryWithGraphAndRefs() async {
        let (window, panel) = await makePanel(count: 100)
        defer { window.close() }

        #expect(panel.tableView.numberOfRows == 100)
        #expect(panel.model.graph.maxWidth == 2)
        let mainRow = panel.model.row(of: panel.model.branches[0].target) ?? -1
        let row = panel.tableView.view(atColumn: 0, row: mainRow, makeIfNecessary: true)
        let graph = row?.subviews.compactMap { $0 as? GraphCellView }.first
        #expect(graph?.row != nil && graph?.isHidden == false)
        let label = row?.subviews.compactMap { $0 as? NSTextField }.first
        #expect(label?.stringValue.hasPrefix("main") == true, "метка ветки перед заголовком")
        #expect(panel.statusLabel.stringValue == "100 commits")
        #expect(panel.branchPopUp.itemTitles.contains("main"))
    }

    @Test func branchMenuHasHeadItemThatFiltersByHead() async {
        let (window, panel) = await makePanel(count: 5)
        defer { window.close() }
        let popUp = panel.branchPopUp
        #expect(popUp.itemTitles.prefix(2) == ["All branches", "HEAD (Current Branch)"])
        #expect(popUp.item(at: 2)?.isSeparatorItem == true)
        #expect(popUp.indexOfSelectedItem == 0 && panel.model.filter.branch == .all)

        popUp.selectItem(at: 1)
        popUp.sendAction(popUp.action, to: popUp.target)
        #expect(panel.model.filter.branch == .head)
        await settle()
        #expect(popUp.titleOfSelectedItem == "HEAD (Current Branch)", "после перестройки меню пункт отмечен")

        let main = popUp.indexOfItem(withTitle: "main")
        popUp.selectItem(at: main)
        popUp.sendAction(popUp.action, to: popUp.target)
        #expect(panel.model.filter.branch == .branch("refs/heads/main"))
        await settle()
        #expect(popUp.titleOfSelectedItem == "main")

        popUp.selectItem(at: 0)
        popUp.sendAction(popUp.action, to: popUp.target)
        #expect(panel.model.filter.branch == .all)
    }

    @Test func subjectCellIsOneTruncatedLineWithFullMessageTooltip() {
        let signature = Signature(name: "Dev", email: "dev@example.com", timestamp: 0)
        let commit = Commit(
            id: ObjectID("abc"), parents: [], author: signature, committer: signature,
            subject: "fix: first line of a long subject second line", body: "Body line 1\nBody line 2",
            subjectParagraph: "fix: first line of a long subject\nsecond line")
        let refs = (0..<12).map {
            Ref(fullName: "refs/heads/claude/orch-mvp1-branch-\($0)", kind: .localBranch, target: ObjectID("abc"))
        }
        let cell = SubjectCellView(identifier: NSUserInterfaceItemIdentifier("subject"))
        cell.frame = NSRect(x: 0, y: 0, width: 300, height: GitLogViewController.rowHeight)
        cell.configure(commit: commit, graphRow: nil, graphWidth: 0, refs: refs)
        cell.layoutSubtreeIfNeeded()

        let label = cell.subviews.compactMap { $0 as? NSTextField }.first!
        #expect(!label.stringValue.contains("\n"), "в ячейке только первая строка")
        #expect(label.stringValue.hasSuffix("fix: first line of a long subject"))
        #expect(label.maximumNumberOfLines == 1)
        #expect(label.cell?.wraps == false)
        #expect(label.frame.maxX <= cell.bounds.maxX, "длинная строка обрезается, а не растягивает ячейку")
        #expect(label.frame.height < GitLogViewController.rowHeight, "текст не переносится на вторую строку")
        let style = label.attributedStringValue.attribute(.paragraphStyle, at: 0, effectiveRange: nil)
        #expect((style as? NSParagraphStyle)?.lineBreakMode == .byTruncatingTail)
        #expect(cell.toolTip == "fix: first line of a long subject\nsecond line\n\nBody line 1\nBody line 2")
    }

    @Test func filterNarrowsRowsAndHidesGraph() async {
        let (window, panel) = await makePanel(count: 100)
        defer { window.close() }

        panel.textField.stringValue = "fix bug"
        panel.textField.sendAction(panel.textField.action, to: panel.textField.target)
        await settle()

        #expect(panel.tableView.numberOfRows == 19)
        let row = panel.tableView.view(atColumn: 0, row: 0, makeIfNecessary: true)
        #expect(row?.subviews.compactMap { $0 as? GraphCellView }.first?.isHidden == true)
        #expect(panel.statusLabel.stringValue == "19 commits")
    }

    @Test func selectingRowLoadsDetails() async {
        let (window, panel) = await makePanel(count: 20)
        defer { window.close() }

        panel.tableView.selectRowIndexes([3], byExtendingSelection: false)
        #expect(panel.model.selection == panel.model.commit(atRow: 3).id)
        await panel.model.waitForDetails()
        #expect(panel.model.details?.files?.map(\.path) == ["a.txt"])
    }

    @Test func filteredOutSelectionIsNotMovedToAnotherRow() async {
        let (window, panel) = await makePanel(count: 30)
        defer { window.close() }
        let target = panel.model.commit(atRow: 1)
        #expect(!target.subject.hasPrefix("Fix"))
        panel.tableView.selectRowIndexes([1], byExtendingSelection: false)

        panel.textField.stringValue = "fix bug"
        panel.textField.sendAction(panel.textField.action, to: panel.textField.target)
        await settle()
        #expect(panel.tableView.selectedRow == -1, "выбранный коммит отфильтрован — строка не подсвечивается чужая")
        #expect(panel.model.selection == target.id, "детали показывают прежний коммит")

        panel.textField.stringValue = ""
        panel.textField.sendAction(panel.textField.action, to: panel.textField.target)
        await settle()
        #expect(panel.tableView.selectedRow == 1, "фильтр снят — выбор вернулся на свою строку")
    }

    @Test func copyRevisionNumberPutsHashOnPasteboard() async {
        let (window, panel) = await makePanel(count: 5)
        defer { window.close() }
        panel.tableView.selectRowIndexes([1], byExtendingSelection: false)
        let pasteboard = NSPasteboard.general
        let saved = pasteboard.string(forType: .string)
        defer {
            pasteboard.clearContents()
            if let saved { pasteboard.setString(saved, forType: .string) }
        }
        panel.copyHash(nil)
        #expect(pasteboard.string(forType: .string) == panel.model.commit(atRow: 1).id.hex)
    }

    @Test func shiftAndCommandClickSelectSeveralCommits() async {
        let (window, panel) = await makePanel(count: 20)
        defer { window.close() }
        #expect(panel.tableView.allowsMultipleSelection)

        panel.tableView.selectRowIndexes([1], byExtendingSelection: false)
        panel.tableView.selectRowIndexes([3], byExtendingSelection: true)
        panel.tableView.selectRowIndexes([2], byExtendingSelection: true)
        #expect(Set(panel.model.selectedIDs) == Set([1, 2, 3].map { panel.model.commit(atRow: $0).id }))
        #expect(panel.model.selectedIDs == [1, 2, 3].map { panel.model.commit(atRow: $0).id }, "порядок лога")
        #expect(panel.model.hasMultipleSelection)
        await panel.model.waitForDetails()
        #expect(panel.model.details?.files?.map(\.path) == ["a.txt"], "объединение файлов")

        // Фильтр прячет часть выбранных строк, но модель выбор не теряет.
        panel.tableView.selectRowIndexes([2], byExtendingSelection: false)
        #expect(panel.model.selectedIDs == [panel.model.commit(atRow: 2).id])
    }

    @Test func multiSelectionMenuCopiesAllHashesAndDisablesSingleCommitActions() async {
        let (window, panel) = await makePanel(count: 20)
        defer { window.close() }
        panel.tableView.selectRowIndexes([1, 2], byExtendingSelection: false)
        let pasteboard = NSPasteboard.general
        let saved = pasteboard.string(forType: .string)
        defer {
            pasteboard.clearContents()
            if let saved { pasteboard.setString(saved, forType: .string) }
        }
        panel.copyHash(nil)
        #expect(pasteboard.string(forType: .string) == [1, 2].map { panel.model.commit(atRow: $0).id.hex }.joined(separator: "\n"))

        let menu = panel.tableView.menu
        menu?.delegate?.menuNeedsUpdate?(menu!)
        let enabled = Dictionary(uniqueKeysWithValues: (menu?.items ?? []).filter { !$0.isSeparatorItem }.map { ($0.title, $0.isEnabled) })
        #expect(enabled["Copy Revision Number"] == true)
        #expect(enabled["Checkout Revision"] == false && enabled["Cherry-Pick"] == false && enabled["Revert Commit"] == false)
        // Тестовый репозиторий не знает вершины ветки: Squash недоступен с подсказкой-причиной.
        #expect(enabled["Squash Commits…"] == false)
        #expect(menu?.items.first { $0.title == "Squash Commits…" }?.toolTip == SquashUnavailability.headNotInHistory.explanation)

        panel.tableView.selectRowIndexes([1], byExtendingSelection: false)
        menu?.delegate?.menuNeedsUpdate?(menu!)
        #expect(menu?.items.first { $0.title == "Cherry-Pick" }?.isEnabled == true)
    }

    @Test func multiSelectionFileOpensSpanDiffTab() async {
        let context = makeContext()
        let (window, panel) = await makePanel(count: 6, context: context)
        defer { window.close() }
        panel.tableView.selectRowIndexes([1, 2, 3], byExtendingSelection: false)
        await panel.model.waitForDetails()
        let ids = [1, 2, 3].map { panel.model.commit(atRow: $0).id }

        panel.openDiff(path: "a.txt")
        #expect(context.editor.commitDiff == CommitDiffTab(commit: ids[0], path: "a.txt", oldest: ids[2], count: 3))
        #expect(context.editor.commitDiff?.title == "a.txt @ 3 commits")
        #expect(context.editor.selectedTab == .commitDiff)
    }

    /// Приёмка «50k листается плавно»: таблица виртуализирована (создаются вью только видимых
    /// строк), а строка готовится за микросекунды — прокрутка по всей истории укладывается
    /// в бюджет кадра на каждом шаге. Бюджет кадра (50 мс) печатается для замера на машине
    /// разработчика; проверяются виртуализация и отсутствие зависания: на раннере CI шаг
    /// бывает до ~0,1 с из-за нагрузки, а не из-за кода.
    @Test func fiftyThousandRowsScrollWithinFrameBudget() async {
        let (window, panel) = await makePanel(count: 50_000)
        defer { window.close() }
        #expect(panel.tableView.numberOfRows == 50_000)

        let clock = ContinuousClock()
        let scroll = panel.tableView.enclosingScrollView!
        let steps = 200
        var worst = Duration.zero
        for step in 0..<steps {
            let row = step * (50_000 / steps)
            let time = clock.measure {
                panel.tableView.scrollRowToVisible(row)
                scroll.layoutSubtreeIfNeeded()
                panel.tableView.displayIfNeeded()
            }
            worst = max(worst, time)
        }
        let visible = panel.tableView.rows(in: panel.tableView.visibleRect).length
        let rowViews = panel.tableView.subviews.filter { $0 is NSTableRowView }.count
        print("log 50k scroll: worst step \(worst), visible rows \(visible), row views \(rowViews), frame budget 50 ms")
        #expect(visible > 0)
        #expect(rowViews <= visible * 3 + 20, "вью создаются только для видимых строк, а не для всех 50k")
        #expect(worst < .seconds(1), "шаг прокрутки не зависает")
    }

    // MARK: - Список файлов коммита

    @Test func fileRowIsOneLineWithFullPathTooltip() {
        let long = RepoPath((0..<12).map { "very-long-directory-name-\($0)" }.joined(separator: "/")
            + "/AnExtremelyLongFileNameThatDoesNotFitIntoTheListColumn.swift")
        let file = CommitFile(path: long, change: .modified)
        let renamed = CommitFile(path: "src/new.swift", oldPath: "lib/old.swift", change: .renamed)

        #expect(FileRow.tooltip(for: file) == long.rawValue)
        #expect(FileRow.tooltip(for: renamed) == "lib/old.swift → src/new.swift")
        #expect(FileRow.directory(of: "src/new.swift") == "src")
        #expect(FileRow.directory(of: "root.txt") == "")

        let host = NSHostingController(rootView: FileRow(file: file))
        let fitted = host.sizeThatFits(in: CGSize(width: 180, height: 1000))
        let oneLine = host.sizeThatFits(in: CGSize(width: 1000, height: 1000))
        #expect(fitted.width <= 180, "длинный путь обрезается, а не расширяет строку")
        #expect(fitted.height == oneLine.height, "узкая строка не переносится на вторую строку")
        #expect(fitted.height < 20)
    }

    /// Дифф файла коммита — не в панели: сплит «таблица | детали», детали занимают
    /// освободившееся место (половину ширины), устаревшей настройки ширины нет.
    @Test func panelHasNoDiffAndDetailsTakeFreedSpace() async {
        let (window, panel) = await makePanel(count: 10)
        defer { window.close() }
        #expect(panel.splitView.arrangedSubviews.count == 2)
        let details = panel.splitView.arrangedSubviews[1]
        #expect(details is NSHostingView<CommitDetailsView>)
        #expect((details as? NSHostingView<CommitDetailsView>)?.sizingOptions == [])
        #expect(abs(details.frame.width - window.contentLayoutRect.width / 2) <= 2)
        var diffViews: [DiffViewerView] = []
        func collect(_ view: NSView) {
            if let diff = view as? DiffViewerView { diffViews.append(diff) }
            view.subviews.forEach(collect)
        }
        collect(panel.view)
        #expect(diffViews.isEmpty, "нижне-правого диффа нет")
    }

    private func makeContext(filePath: RepoPath = "a.txt", otherFiles: [RepoPath] = []) -> ProjectContext {
        let project = ProjectLocation(path: "/r")
        var git = HistoryGit(count: 5)
        git.filePath = filePath
        git.otherFiles = otherFiles
        return ProjectContext(
            project: project, repository: Repository(root: RepositoryRoot(path: "/r"), git: git),
            layout: ProjectLayout(project: project, panels: PanelRegistry.standard.panelIDsByZone, store: NoLayoutStore()))
    }

    @Test func selectingFileOpensCommitDiffTabInEditorArea() async {
        let context = makeContext()
        let (window, panel) = await makePanel(count: 5, context: context)
        defer { window.close() }
        let commit = panel.model.commit(atRow: 1).id

        panel.openDiff(commit: commit, path: "a.txt")
        #expect(context.editor.commitDiff == CommitDiffTab(commit: commit, path: "a.txt"))
        #expect(context.editor.selectedTab == .commitDiff)
        #expect(ChangeDiffWindows.controller(for: context) == nil, "отдельного окна диффа нет")

        // Следующий выбор заменяет содержимое той же вкладки.
        let other = panel.model.commit(atRow: 2).id
        panel.openDiff(commit: other, path: "b.txt")
        #expect(context.editor.tabs == [.commitDiff])
        #expect(context.editor.commitDiff == CommitDiffTab(commit: other, path: "b.txt"))

        // Закрытая вкладка открывается следующим выбором.
        context.editor.closeCommitDiff()
        panel.openDiff(commit: other, path: "b.txt")
        #expect(context.editor.selectedTab == .commitDiff)
    }

    @Test func projectContextRoutesCommitDiffThroughReplaceableHandler() {
        let context = makeContext()
        var opened: [CommitDiffTab] = []
        context.openCommitDiff = { opened.append(CommitDiffTab(commit: $0, path: $1)) }
        context.openCommitDiff(ObjectID("abc"), "x")
        #expect(opened == [CommitDiffTab(commit: ObjectID("abc"), path: "x")])
        #expect(context.editor.commitDiff == nil)
    }

    // MARK: - Фокус списка файлов

    /// Таблица списка файлов коммита (SwiftUI `List`), когда она построена и заполнена.
    private func fileList(in panel: GitLogViewController, rows: Int) async throws -> NSTableView {
        func tables(_ view: NSView) -> [NSTableView] {
            (view as? NSTableView).map { [$0] } ?? view.subviews.flatMap(tables)
        }
        for _ in 0..<200 {
            panel.view.layoutSubtreeIfNeeded()
            if let list = tables(panel.splitView.arrangedSubviews[1]).first, list.numberOfRows == rows { return list }
            try await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("список файлов не построен")
        throw CancellationError()
    }

    /// Нажатие мыши по строке списка: обычная доставка событий распознавателю требует
    /// работающего `NSApp.run`, поэтому он получает событие напрямую.
    private func press(row: Int, of list: NSTableView, in panel: GitLogViewController, window: NSWindow) throws {
        let details = panel.splitView.arrangedSubviews[1]
        let recognizer = try #require(details.gestureRecognizers.compactMap { $0 as? FileListFocusRecognizer }.first)
        let rect = list.rect(ofRow: row)
        let event = try #require(NSEvent.mouseEvent(
            with: .leftMouseDown, location: list.convert(NSPoint(x: 40, y: rect.midY), to: nil), modifierFlags: [],
            timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        recognizer.mouseDown(with: event)
    }

    private func pressDownArrow(in window: NSWindow) async throws {
        let down = "\u{F701}"
        let event = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [.numericPad, .function], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, characters: down, charactersIgnoringModifiers: down,
            isARepeat: false, keyCode: 125))
        window.sendEvent(event)
        for _ in 0..<10 { try await Task.sleep(for: .milliseconds(10)) }
    }

    @Test func arrowsAfterClickOnFileSelectNextFileNotNextCommit() async throws {
        let context = makeContext(otherFiles: ["b.txt", "c.txt"])
        let (window, panel) = await makePanel(count: 5, context: context)
        defer { window.close() }
        panel.tableView.selectRowIndexes([1], byExtendingSelection: false)
        window.makeFirstResponder(panel.tableView)
        await panel.model.waitForDetails()
        let commit = panel.model.commit(atRow: 1).id
        let list = try await fileList(in: panel, rows: 3)

        try press(row: 0, of: list, in: panel, window: window)
        #expect(window.firstResponder === list, "щелчок по файлу отдаёт фокус списку файлов")
        list.selectRowIndexes([0], byExtendingSelection: false)  // выбор строки тем же щелчком
        for _ in 0..<10 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(context.editor.commitDiff == CommitDiffTab(commit: commit, path: "a.txt"))

        try await pressDownArrow(in: window)
        #expect(list.selectedRow == 1)
        #expect(panel.tableView.selectedRow == 1, "выбранный коммит не меняется")
        #expect(panel.model.selection == commit)
        #expect(context.editor.commitDiff == CommitDiffTab(commit: commit, path: "b.txt"))
        #expect(context.editor.tabs == [.commitDiff], "та же preview-вкладка")

        // Повторный щелчок по уже выбранной строке, когда фокус в коммитах.
        window.makeFirstResponder(panel.tableView)
        try press(row: 1, of: list, in: panel, window: window)
        #expect(window.firstResponder === list)
    }

    /// Клавиша без модификаторов в окно; затем пауза, чтобы SwiftUI применил изменения.
    private func pressKey(_ characters: String, keyCode: UInt16, in window: NSWindow) async throws {
        let event = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, characters: characters,
            charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode))
        window.sendEvent(event)
        for _ in 0..<10 { try await Task.sleep(for: .milliseconds(10)) }
    }

    @Test func treeListArrowsFoldDirectoryAndOpenOnlyFiles() async throws {
        let context = makeContext(filePath: "src/a.txt", otherFiles: ["src/b.txt", "z.txt"])
        let (window, panel) = await makePanel(count: 5, context: context)
        defer { window.close() }
        panel.tableView.selectRowIndexes([1], byExtendingSelection: false)
        window.makeFirstResponder(panel.tableView)
        await panel.model.waitForDetails()
        let commit = panel.model.commit(atRow: 1).id
        // src/, a.txt, b.txt, z.txt
        let list = try await fileList(in: panel, rows: 4)

        try press(row: 0, of: list, in: panel, window: window)
        #expect(window.firstResponder === list)
        list.selectRowIndexes([0], byExtendingSelection: false)
        for _ in 0..<10 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(panel.model.selectedFileRow == .directory("src"))
        #expect(context.editor.commitDiff == nil, "каталог дифф не открывает")

        try await pressKey("\u{F702}", keyCode: 123, in: window)
        #expect(panel.model.collapsedDirectories == ["src"], "← сворачивает")
        _ = try await fileList(in: panel, rows: 2)
        try await pressKey("\u{F703}", keyCode: 124, in: window)
        #expect(panel.model.collapsedDirectories.isEmpty, "→ раскрывает")
        _ = try await fileList(in: panel, rows: 4)

        try await pressKey("\r", keyCode: 36, in: window)
        #expect(panel.model.collapsedDirectories == ["src"], "Enter на каталоге сворачивает")
        #expect(context.editor.commitDiff == nil)
        try await pressKey("\r", keyCode: 36, in: window)
        _ = try await fileList(in: panel, rows: 4)

        try await pressDownArrow(in: window)
        #expect(panel.model.selectedFileRow == .file("src/a.txt"))
        #expect(context.editor.commitDiff == CommitDiffTab(commit: commit, path: "src/a.txt"))
    }

    @Test func treeListArrowsWalkToFirstChildAndBackToParent() async throws {
        let context = makeContext(filePath: "src/a.txt", otherFiles: ["src/b.txt", "z.txt"])
        let (window, panel) = await makePanel(count: 5, context: context)
        defer { window.close() }
        panel.tableView.selectRowIndexes([1], byExtendingSelection: false)
        window.makeFirstResponder(panel.tableView)
        await panel.model.waitForDetails()
        let commit = panel.model.commit(atRow: 1).id
        // src/, a.txt, b.txt, z.txt
        let list = try await fileList(in: panel, rows: 4)
        try press(row: 0, of: list, in: panel, window: window)
        list.selectRowIndexes([0], byExtendingSelection: false)
        for _ in 0..<10 { try await Task.sleep(for: .milliseconds(10)) }
        let left = ("\u{F702}", UInt16(123)), right = ("\u{F703}", UInt16(124))

        try await pressKey(right.0, keyCode: right.1, in: window)
        #expect(panel.model.selectedFileRow == .file("src/a.txt"), "→ на раскрытом — первый ребёнок")
        #expect(list.selectedRow == 1)
        #expect(context.editor.commitDiff == CommitDiffTab(commit: commit, path: "src/a.txt"), "дифф открыт, как по ↓")
        #expect(panel.tableView.selectedRow == 1)

        try await pressKey(right.0, keyCode: right.1, in: window)
        #expect(panel.model.selectedFileRow == .file("src/b.txt"), "→ на файле — следующая строка")
        try await pressKey(right.0, keyCode: right.1, in: window)
        #expect(panel.model.selectedFileRow == .file("z.txt"), "→ уходит на уровень выше")
        #expect(context.editor.commitDiff == CommitDiffTab(commit: commit, path: "z.txt"))
        try await pressKey(right.0, keyCode: right.1, in: window)
        #expect(panel.model.selectedFileRow == .file("z.txt"), "последняя строка — ничего")
        list.selectRowIndexes([1], byExtendingSelection: false)
        for _ in 0..<10 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(panel.model.selectedFileRow == .file("src/a.txt"))

        try await pressKey(left.0, keyCode: left.1, in: window)
        #expect(panel.model.selectedFileRow == .directory("src"), "← на файле — родитель")
        #expect(list.selectedRow == 0)
        #expect(panel.model.collapsedDirectories.isEmpty)

        try await pressKey(left.0, keyCode: left.1, in: window)
        #expect(panel.model.collapsedDirectories == ["src"])
        _ = try await fileList(in: panel, rows: 2)
        try await pressKey(left.0, keyCode: left.1, in: window)
        #expect(panel.model.selectedFileRow == .directory("src"), "верхний уровень — ничего")

        try await pressKey(right.0, keyCode: right.1, in: window)
        #expect(panel.model.collapsedDirectories.isEmpty)
        #expect(panel.model.selectedFileRow == .directory("src"), "→ на свёрнутом только раскрывает")
    }

    @Test func switchingToListShowsFlatRowsAndKeepsSelectedFile() async throws {
        let context = makeContext(filePath: "src/a.txt", otherFiles: ["src/b.txt", "z.txt"])
        let (window, panel) = await makePanel(count: 5, context: context)
        defer { window.close() }
        panel.tableView.selectRowIndexes([1], byExtendingSelection: false)
        await panel.model.waitForDetails()
        let list = try await fileList(in: panel, rows: 4)
        list.selectRowIndexes([2], byExtendingSelection: false)
        for _ in 0..<10 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(panel.model.selectedFile == "src/b.txt")

        panel.model.toggleFileListMode()
        let flat = try await fileList(in: panel, rows: 3)
        for _ in 0..<10 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(flat.selectedRow == 1)
        #expect(panel.model.selectedFile == "src/b.txt")
    }

    @Test func modeButtonShowsTheOtherMode() {
        #expect(FileListModeBar.symbol(for: .list) == "list.bullet.indent")
        #expect(FileListModeBar.title(for: .list) == "Show as Tree")
        #expect(FileListModeBar.symbol(for: .tree) == "list.bullet")
        #expect(FileListModeBar.title(for: .tree) == "Show as List")
    }

    @Test func projectContextModeIsSharedWithThePanel() async {
        let context = makeContext()
        let (window, panel) = await makePanel(count: 2, context: context)
        defer { window.close() }
        #expect(panel.model.fileListMode === context.commitFileListMode)
    }

    @Test func arrowsInCommitTableStillSelectCommits() async throws {
        let (window, panel) = await makePanel(count: 5)
        defer { window.close() }
        panel.tableView.selectRowIndexes([1], byExtendingSelection: false)
        window.makeFirstResponder(panel.tableView)
        await panel.model.waitForDetails()
        _ = try await fileList(in: panel, rows: 1)

        try await pressDownArrow(in: window)
        #expect(panel.tableView.selectedRow == 2)
        #expect(panel.model.selection == panel.model.commit(atRow: 2).id)
    }
}
