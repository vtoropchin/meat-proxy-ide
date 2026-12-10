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
        [FileDiff(oldPath: filePath, newPath: filePath, change: .modified)]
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
        count: Int, filePath: RepoPath = "a.txt", context: ProjectContext? = nil,
        defaults: UserDefaults = GitLogPanelTests.freshDefaults()
    ) async -> (NSWindow, GitLogViewController) {
        var git = HistoryGit(count: count)
        git.filePath = filePath
        let repository = context?.repository ?? Repository(root: RepositoryRoot(path: "/r"), git: git)
        await repository.refresh()
        let controller = GitLogViewController(repository: repository, context: context, defaults: defaults)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1400, height: 400), styleMask: [.titled, .resizable],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = controller.view
        await controller.model.waitUntilLoaded()
        await settle()
        window.contentView?.layoutSubtreeIfNeeded()
        await settle()  // начальные доли сплитов задаются после первой раскладки
        return (window, controller)
    }

    /// Пустые настройки для теста: ширина списка файлов не берётся из настоящих.
    static func freshDefaults() -> UserDefaults {
        let name = "GitLogPanelTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    /// Дать отработать задачам главного актора (наблюдение модели → таблица).
    private func settle() async {
        for _ in 0..<20 { await Task.yield() }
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

    /// Приёмка «50k листается плавно»: таблица виртуализирована (создаются вью только видимых
    /// строк), а строка готовится за микросекунды — прокрутка по всей истории укладывается
    /// в бюджет кадра на каждом шаге.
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
        print("log 50k scroll: worst step \(worst), visible rows \(visible)")
        #expect(worst < .milliseconds(50), "шаг прокрутки (отрисовка видимых строк)")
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

    /// Тянуть разделитель между списком файлов и диффом, как пользователь.
    private func drag(_ panel: GitLogViewController, filesWidth: CGFloat) {
        let split = panel.detailsSplit
        split.setPosition(filesWidth, ofDividerAt: 0)
        split.layoutSubtreeIfNeeded()
        NotificationCenter.default.post(
            name: NSSplitView.didResizeSubviewsNotification, object: split,
            userInfo: ["NSSplitViewDividerIndex": 0, GitLogViewController.userResizeKey: 1])
    }

    @Test func filesListWidthFollowsDividerWithLongPathsAndIsRemembered() async {
        let defaults = Self.freshDefaults()
        let long = RepoPath((0..<20).map { "directory-\($0)" }.joined(separator: "/") + "/File.swift")
        let (window, panel) = await makePanel(count: 10, filePath: long, defaults: defaults)
        panel.tableView.selectRowIndexes([0], byExtendingSelection: false)
        await panel.model.waitForDetails()
        await settle()
        window.contentView?.layoutSubtreeIfNeeded()
        let details = panel.detailsSplit.arrangedSubviews[0]
        let tableWidth = panel.splitView.arrangedSubviews[0].frame.width
        #expect((details as? NSHostingView<CommitDetailsView>)?.sizingOptions == [])
        #expect(defaults.object(forKey: GitLogViewController.filesWidthKey) == nil, "начальная раскладка не сохраняется")

        drag(panel, filesWidth: 420)
        #expect(abs(details.frame.width - 420) <= 1, "разделитель расширяет список")
        drag(panel, filesWidth: 250)
        #expect(abs(details.frame.width - 250) <= 1, "и сужает его при длинных путях")
        #expect(defaults.double(forKey: GitLogViewController.filesWidthKey) == 250)

        #expect(panel.splitView.arrangedSubviews[0].frame.width == tableWidth, "таблица не сдвигается")

        drag(panel, filesWidth: 50)
        #expect(details.frame.width >= GitLogViewController.minFilesWidth - 0.5, "минимум 200 pt")
        #expect(defaults.double(forKey: GitLogViewController.filesWidthKey) >= GitLogViewController.minFilesWidth)
        window.close()

        // Новая панель (следующий запуск) берёт сохранённую ширину.
        defaults.set(333.0, forKey: GitLogViewController.filesWidthKey)
        let (again, reopened) = await makePanel(count: 10, defaults: defaults)
        defer { again.close() }
        #expect(abs(reopened.detailsSplit.arrangedSubviews[0].frame.width - 333) <= 1)
    }

    /// Настоящее изменение размера окна и сдвиг разделителя таблицы (AppKit присылает
    /// `didResizeSubviews` с номером разделителя) не перезаписывают ширину пользователя.
    @Test func windowAndTableResizeDoNotOverwriteUserFilesWidth() async {
        let defaults = Self.freshDefaults()
        let (window, panel) = await makePanel(count: 10, defaults: defaults)
        defer { window.close() }
        let details = panel.detailsSplit.arrangedSubviews[0]
        drag(panel, filesWidth: 450)
        #expect(defaults.double(forKey: GitLogViewController.filesWidthKey) == 450)

        var indexedResizes = 0
        let observer = NotificationCenter.default.addObserver(
            forName: NSSplitView.didResizeSubviewsNotification, object: panel.detailsSplit, queue: nil
        ) { note in
            if note.userInfo?["NSSplitViewDividerIndex"] != nil { indexedResizes += 1 }
        }
        defer { NotificationCenter.default.removeObserver(observer) }

        // Окно уже: таблица дошла до минимума, список файлов ужат (дифф — тоже до минимума).
        window.setContentSize(NSSize(width: 900, height: 400))
        window.contentView?.layoutSubtreeIfNeeded()
        #expect(details.frame.width < 450, "сужение окна действительно меняет ширину списка")
        // Сдвиг разделителя таблицы вправо ужимает правую часть.
        window.setContentSize(NSSize(width: 1400, height: 400))
        window.contentView?.layoutSubtreeIfNeeded()
        panel.splitView.setPosition(1000, ofDividerAt: 0)
        panel.splitView.layoutSubtreeIfNeeded()
        panel.detailsSplit.layoutSubtreeIfNeeded()
        await settle()

        print("log files width: indexed resize notifications \(indexedResizes)")
        #expect(defaults.double(forKey: GitLogViewController.filesWidthKey) == 450, "сохранена ширина пользователя")
    }

    private func makeContext() -> ProjectContext {
        let project = ProjectLocation(path: "/r")
        return ProjectContext(
            project: project, repository: Repository(root: RepositoryRoot(path: "/r"), git: HistoryGit(count: 5)),
            layout: ProjectLayout(project: project, panels: PanelRegistry.standard.panelIDsByZone, store: NoLayoutStore()))
    }

    @Test func doubleClickOpensOneCommitDiffWindowOnVisibleFrameClosedWithProject() async {
        let context = makeContext()
        let (projectWindow, panel) = await makePanel(count: 5, context: context)
        let commit = panel.model.commit(atRow: 1).id

        panel.openDiffWindow(commit: commit, path: "a.txt")
        let diff = ChangeDiffWindows.controller(for: context, kind: .commit)
        #expect(diff?.viewer.source == .commit(commit, "a.txt"))
        #expect(diff?.window?.isVisible == true)
        let screen = projectWindow.screen ?? NSScreen.main
        #expect(diff?.window?.frame == screen?.visibleFrame, "окно на всю видимую область экрана окна проекта")
        #expect(diff?.window?.styleMask.contains(.fullScreen) == false, "не системный полноэкранный режим")
        #expect(ChangeDiffWindows.controller(for: context) == nil, "окно диффа изменений не затронуто")

        // Повторный двойной щелчок: то же окно, другой файл.
        let other = panel.model.commit(atRow: 2).id
        panel.openDiffWindow(commit: other, path: "b.txt")
        #expect(ChangeDiffWindows.controller(for: context, kind: .commit) === diff)
        #expect(diff?.viewer.source == .commit(other, "b.txt"))
        #expect(diff?.window?.title == "b.txt — \(other.short())")

        projectWindow.close()
        #expect(diff?.window?.isVisible == false, "окно диффа закрывается с окном проекта")
        #expect(ChangeDiffWindows.controller(for: context, kind: .commit) == nil)
    }
}
