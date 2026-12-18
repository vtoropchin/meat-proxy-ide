import AppKit
import Core
import SwiftUI

extension PanelDescriptor {
    /// Панель Git log (снизу): заменяет заглушку `.gitLog`.
    public static var gitLogPanel: PanelDescriptor {
        PanelDescriptor(
            id: .gitLog, title: String(localized: "Git", table: "UIGit", comment: "Tool window title"), zone: .bottom, order: 200, icon: .octicon(.gitBranch)
        ) { context in
            guard let repository = context.repository else { return NSView() }
            return GitLogViewController(repository: repository, context: context).view
        }
        .requiringRepository()
    }
}

/// Форматы дат лога.
enum LogFormatting {
    @MainActor private static let short: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .short
        formatter.timeStyle = .short
        return formatter
    }()

    @MainActor private static let full: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .medium
        return formatter
    }()

    @MainActor static func shortDate(_ timestamp: Int64) -> String {
        short.string(from: Date(timeIntervalSince1970: TimeInterval(timestamp)))
    }

    @MainActor static func fullDate(_ timestamp: Int64) -> String {
        full.string(from: Date(timeIntervalSince1970: TimeInterval(timestamp)))
    }
}

/// Вью панели держит свой контроллер: панель создаётся один раз на окно, и контроллер
/// живёт, пока живёт вью.
private final class GitLogContainerView: NSView {
    var controller: GitLogViewController?
    /// Первая раскладка с настоящей шириной: начальные доли таблицы и деталей.
    var onFirstLayout: ((CGFloat) -> Void)?

    override var wantsUpdateLayer: Bool { true }

    /// Фон панели; вызывается и при смене системной темы.
    override func updateLayer() {
        layer?.backgroundColor = NSColor.theme(.panelBackground).cgColor
    }

    override func layout() {
        super.layout()
        if bounds.width > 0, let action = onFirstLayout {
            onFirstLayout = nil
            // После прохода раскладки: действие само раскладывает сплиты, а внутри layout()
            // предка вложенная раскладка — рекурсия.
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                action(bounds.width)
            }
        }
    }
}

/// Панель Git log: фильтры, таблица коммитов с графом (виртуализированная) и детали
/// выбранного коммита. Выбор файла коммита открывает его дифф в preview-вкладке центральной
/// области (`ProjectContext.openCommitDiff`). Данные и действия — `GitLogModel` (Core).
@MainActor
public final class GitLogViewController: NSObject {
    public let model: GitLogModel
    /// Вью панели. Держит контроллер сама (контроллер держит её слабо — без цикла ссылок).
    public var view: NSView { container ?? NSView() }
    private weak var container: GitLogContainerView?

    let tableView = NSTableView()
    let branchPopUp = NSPopUpButton(frame: .zero, pullsDown: false)
    let textField = NSSearchField().disableFocusRing()
    let authorField = NSSearchField().disableFocusRing()
    let statusLabel = NSTextField(labelWithString: "")
    /// Сплит «таблица | детали коммита».
    let splitView = NSSplitView()
    /// Окно проекта: дифф файла коммита открывается в его центральной области. `nil` — некуда.
    private weak var context: ProjectContext?

    static let minDetailsWidth: CGFloat = 200

    private enum Column {
        static let subject = NSUserInterfaceItemIdentifier("subject")
        static let author = NSUserInterfaceItemIdentifier("author")
        static let date = NSUserInterfaceItemIdentifier("date")
        static let hash = NSUserInterfaceItemIdentifier("hash")
    }

    static let rowHeight: CGFloat = 22
    /// Выбор таблицы ставит модель (перестройка таблицы): это не выбор пользователя.
    private var isRestoringSelection = false

    public init(repository: Repository, context: ProjectContext? = nil) {
        model = GitLogModel(repository: repository, fileListMode: context?.commitFileListMode)
        self.context = context
        let container = GitLogContainerView()
        self.container = container
        super.init()
        container.wantsLayer = true
        container.controller = self
        buildViews()
        context?.commitDiffNavigation = { [weak self] commit, path in self?.fileNavigation(commit: commit, path: path) }
        model.startReload()
        model.startObservingRefs()
        trackHistory()
        trackStatus()
        trackBranches()
    }

    // MARK: - Вью

    private func buildViews() {
        branchPopUp.controlSize = .small
        branchPopUp.font = .systemFont(ofSize: 11)
        branchPopUp.target = self
        branchPopUp.action = #selector(branchChanged(_:))
        rebuildBranchMenu()

        textField.placeholderString = String(localized: "Text or hash", table: "UIGit", comment: "Log filter placeholder")
        textField.controlSize = .small
        textField.font = .systemFont(ofSize: 11)
        textField.sendsSearchStringImmediately = false
        textField.target = self
        textField.action = #selector(filterChanged(_:))
        authorField.placeholderString = String(localized: "Author", table: "UIGit", comment: "Log filter placeholder")
        authorField.controlSize = .small
        authorField.font = .systemFont(ofSize: 11)
        authorField.target = self
        authorField.action = #selector(filterChanged(_:))
        statusLabel.font = .systemFont(ofSize: 11)
        statusLabel.textColor = .theme(.textSecondary)
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let filterBar = NSStackView(views: [textField, branchPopUp, authorField, statusLabel])
        filterBar.orientation = .horizontal
        filterBar.spacing = 6
        filterBar.edgeInsets = NSEdgeInsets(top: 4, left: 6, bottom: 4, right: 6)
        textField.widthAnchor.constraint(equalToConstant: 200).isActive = true
        authorField.widthAnchor.constraint(equalToConstant: 120).isActive = true
        branchPopUp.widthAnchor.constraint(equalToConstant: 160).isActive = true

        configureTable()
        let scroll = NSScrollView()
        scroll.documentView = tableView
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false

        let left = NSStackView(views: [filterBar, scroll])
        left.orientation = .vertical
        left.spacing = 0
        left.alignment = .leading
        filterBar.widthAnchor.constraint(equalTo: left.widthAnchor).isActive = true
        scroll.widthAnchor.constraint(equalTo: left.widthAnchor).isActive = true

        let details = NSHostingView(rootView: CommitDetailsView(
            model: model,
            onOpenFile: { [weak self] path in self?.openDiff(path: path) }))
        // Без ограничений от содержимого SwiftUI: идеальная ширина длинных путей не должна
        // задавать ширину деталей — её задаёт разделитель. Минимум — своё ограничение ниже.
        details.sizingOptions = []
        // Щелчок по файлу отдаёт фокус списку файлов: ↑/↓ выбирают соседний файл.
        details.addGestureRecognizer(FileListFocusRecognizer())
        details.widthAnchor.constraint(greaterThanOrEqualToConstant: Self.minDetailsWidth).isActive = true

        let split = splitView
        split.isVertical = true
        split.dividerStyle = .thin
        split.addArrangedSubview(left)
        split.addArrangedSubview(details)
        // При изменении ширины растёт и ужимается в первую очередь таблица.
        split.setHoldingPriority(.defaultLow, forSubviewAt: 0)
        split.setHoldingPriority(.defaultLow + 20, forSubviewAt: 1)
        left.widthAnchor.constraint(greaterThanOrEqualToConstant: 320).isActive = true

        split.translatesAutoresizingMaskIntoConstraints = false
        guard let view = container else { return }
        view.onFirstLayout = { [weak self] width in
            self?.applyInitialLayout(width: width)
        }
        view.addSubview(split)
        NSLayoutConstraint.activate([
            split.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            split.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            split.topAnchor.constraint(equalTo: view.topAnchor),
            split.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
    }

    /// Начальные доли: таблица и детали коммита — по половине.
    private func applyInitialLayout(width: CGFloat) {
        splitView.setPosition((width * 0.5).rounded(), ofDividerAt: 0)
        splitView.layoutSubtreeIfNeeded()
    }

    private func configureTable() {
        func column(_ id: NSUserInterfaceItemIdentifier, _ title: String, width: CGFloat) -> NSTableColumn {
            let column = NSTableColumn(identifier: id)
            column.title = title
            column.width = width
            return column
        }
        let subject = column(Column.subject, String(localized: "Subject", table: "UIGit", comment: "Log table column"), width: 300)
        subject.minWidth = 120
        subject.resizingMask = [.autoresizingMask, .userResizingMask]
        tableView.addTableColumn(subject)
        tableView.addTableColumn(column(Column.author, String(localized: "Author", table: "UIGit", comment: "Log table column"), width: 130))
        tableView.addTableColumn(column(Column.date, String(localized: "Date", table: "UIGit", comment: "Log table column"), width: 120))
        tableView.addTableColumn(column(Column.hash, String(localized: "Hash", table: "UIGit", comment: "Log table column"), width: 72))
        tableView.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        tableView.rowHeight = Self.rowHeight
        // Без зазора между строками: линии графа соседних строк смыкаются.
        tableView.intercellSpacing = NSSize(width: 0, height: 0)
        tableView.style = .plain
        tableView.backgroundColor = .theme(.panelBackground)
        tableView.gridStyleMask = []
        tableView.allowsMultipleSelection = true
        tableView.dataSource = self
        tableView.delegate = self
        tableView.menu = makeMenu()
    }

    // MARK: - Модель → вью

    /// Строки таблицы: история, фильтр, граф, метки ссылок.
    private func trackHistory() {
        withObservationTracking {
            _ = model.visible
            _ = model.graph
            _ = model.refsByCommit
            _ = model.showsGraph
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                self?.reloadTable()
                self?.trackHistory()
            }
        }
    }

    private func reloadTable() {
        isRestoringSelection = true
        defer { isRestoringSelection = false }
        tableView.reloadData()
        // reloadData сохраняет номера выбранных строк, а не коммиты: выбор ставится заново.
        // Отфильтрованный коммит остаётся в деталях, но чужая строка не подсвечивается.
        let rows = IndexSet(model.selectedIDs.compactMap { model.row(of: $0) })
        if rows.isEmpty {
            tableView.deselectAll(nil)
        } else {
            tableView.selectRowIndexes(rows, byExtendingSelection: false)
        }
    }

    private func trackStatus() {
        let text = withObservationTracking {
            statusText()
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.trackStatus() }
        }
        statusLabel.stringValue = text
        let isError = model.loadError != nil || model.actionError != nil
        statusLabel.textColor = .theme(isError ? .statusError : .textSecondary)
        statusLabel.toolTip = text
    }

    private func statusText() -> String {
        if let error = model.actionError { return error.message.isEmpty ? String(localized: "Action failed", table: "UIGit", comment: "Log status line") : error.message }
        if let error = model.loadError { return error.message.isEmpty ? String(localized: "Cannot read history", table: "UIGit", comment: "Log status line") : error.message }
        if model.isLoading { return String(localized: "Loading…", table: "UIGit", comment: "Log status line") }
        if model.isPerformingAction { return String(localized: "Working…", table: "UIGit", comment: "Log status line while an action runs") }
        let count = model.visible.count
        var text = count == 1 ? String(localized: "1 commit", table: "UIGit", comment: "Log status line, exactly one commit") : String(localized: "\(count) commits", table: "UIGit", comment: "Log status line, number of commits")
        if model.isTruncated { text += " " + String(localized: "(first \(String(GitLogModel.commitLimit)))", table: "UIGit", comment: "Log status line suffix: history is truncated to the first N commits") }
        return text
    }

    /// Меню веток следует за ссылками репозитория и фильтром (лог перечитывает сама модель).
    private func trackBranches() {
        withObservationTracking {
            _ = model.branches
            _ = model.filter.branch
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.trackBranches() }
        }
        rebuildBranchMenu()
    }

    private func rebuildBranchMenu() {
        let menu = NSMenu()
        let all = NSMenuItem(title: String(localized: "All branches", table: "UIGit", comment: "Log branch filter"), action: nil, keyEquivalent: "")
        menu.addItem(all)
        let head = NSMenuItem(title: String(localized: "HEAD (Current Branch)", table: "UIGit", comment: "Log branch filter"), action: nil, keyEquivalent: "")
        head.representedObject = LogBranchFilter.head
        menu.addItem(head)
        var selected = model.filter.branch == .head ? head : all
        let branches = model.branches
        if !branches.isEmpty { menu.addItem(.separator()) }
        for ref in branches {
            let item = NSMenuItem(title: ref.shortName, action: nil, keyEquivalent: "")
            item.representedObject = LogBranchFilter.branch(ref.fullName)
            menu.addItem(item)
            if model.filter.branch == .branch(ref.fullName) { selected = item }
        }
        branchPopUp.menu = menu
        branchPopUp.select(selected)
    }

    // MARK: - Действия пользователя

    @objc private func branchChanged(_ sender: NSPopUpButton) {
        model.filter.branch = sender.selectedItem?.representedObject as? LogBranchFilter ?? .all
    }

    @objc private func filterChanged(_ sender: NSSearchField) {
        var filter = model.filter
        filter.text = textField.stringValue
        filter.author = authorField.stringValue
        model.filter = filter
    }

    /// Выбор файла коммита (щелчок, стрелки, Enter, двойной щелчок): дифф в preview-вкладке
    /// центральной области окна.
    func openDiff(commit: ObjectID, path: RepoPath) {
        context?.openCommitDiff(commit, path)
    }

    /// Дифф файла из списка файлов выбранных коммитов: одного коммита или объединённый.
    func openDiff(path: RepoPath) {
        guard let tab = model.diffTab(for: path) else { return }
        if tab.oldest == nil {
            openDiff(commit: tab.commit, path: path)
        } else {
            context?.openCommitDiffTab(tab)
        }
    }

    /// F7 / ⇧F7 на краю диффа коммита: соседний файл из списка файлов. Открытие выделяет его в
    /// списке (`selectedFile`) и показывает дифф; фокус остаётся в диффе.
    func fileNavigation(commit: ObjectID, path: RepoPath) -> DiffFileNavigation? {
        guard model.details?.commit.id == commit || model.selectedIDs.contains(commit) else { return nil }
        return DiffFileNavigation(
            neighborName: { [weak self] direction in
                self?.model.neighborFile(of: path, in: commit, direction: direction)?.fileName
            },
            neighborID: { [weak self] direction in
                self?.model.neighborFile(of: path, in: commit, direction: direction)?.rawValue
            },
            open: { [weak self] direction in
                guard let self, let next = self.model.neighborFile(of: path, in: commit, direction: direction)
                else { return }
                self.model.selectFile(next)
                self.openDiff(path: next)
            })
    }

    private func makeMenu() -> NSMenu {
        let menu = NSMenu()
        menu.delegate = self
        menu.addItem(withTitle: String(localized: "Copy Revision Number", table: "UIGit", comment: "Log context menu item"), action: #selector(copyHash(_:)), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: String(localized: "Checkout Revision", table: "UIGit", comment: "Log context menu item"), action: #selector(checkoutRevision(_:)), keyEquivalent: "").target = self
        menu.addItem(withTitle: String(localized: "Cherry-Pick", table: "UIGit", comment: "Log context menu item"), action: #selector(cherryPick(_:)), keyEquivalent: "").target = self
        menu.addItem(withTitle: String(localized: "Revert Commit", table: "UIGit", comment: "Log context menu item"), action: #selector(revertCommit(_:)), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: String(localized: "Squash Commits…", table: "UIGit", comment: "Log context menu item"), action: #selector(squashCommits(_:)), keyEquivalent: "").target = self
        return menu
    }

    /// Коммит под контекстным меню (щелчок правой кнопкой) или выбранный.
    private var targetCommit: Commit? {
        let row = tableView.clickedRow >= 0 ? tableView.clickedRow : tableView.selectedRow
        guard row >= 0, row < model.visible.count else { return nil }
        return model.commit(atRow: row)
    }

    @objc func copyHash(_ sender: Any?) {
        // Мультивыбор: все хэши, по одному в строке, в порядке лога.
        let text: String
        if model.hasMultipleSelection {
            text = model.selectedIDs.map(\.hex).joined(separator: "\n")
        } else if let commit = targetCommit {
            text = commit.id.hex
        } else {
            return
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    /// Лист Squash Commits для выбранных коммитов; недоступное правило (C3) — ничего не делает.
    @objc func squashCommits(_ sender: Any?) {
        guard !model.isPerformingAction, case .success(let plan) = model.squashPlan,
            let window = container?.window
        else { return }
        SquashSheet.present(SquashDialogModel(plan: plan, log: model), over: window)
    }

    @objc func checkoutRevision(_ sender: Any?) { perform(.checkout) }
    @objc func cherryPick(_ sender: Any?) { perform(.cherryPick) }
    @objc func revertCommit(_ sender: Any?) { perform(.revert) }

    private func perform(_ action: LogAction) {
        guard let commit = targetCommit, !model.isPerformingAction else { return }
        Task { await model.perform(action, on: commit) }
    }
}

// MARK: - Таблица

extension GitLogViewController: NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate {
    public func numberOfRows(in tableView: NSTableView) -> Int {
        model.visible.count
    }

    public func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let id = tableColumn?.identifier, row < model.visible.count else { return nil }
        let commit = model.commit(atRow: row)
        if id == Column.subject {
            let cell = tableView.makeView(withIdentifier: id, owner: nil) as? SubjectCellView ?? SubjectCellView(identifier: id)
            let graphWidth = model.showsGraph ? GraphMetrics.width(lanes: model.graph.maxWidth) : 0
            cell.configure(
                commit: commit, graphRow: model.showsGraph ? model.graphRow(atRow: row) : nil,
                graphWidth: graphWidth, refs: model.refsByCommit[commit.id] ?? [])
            return cell
        }
        let cell = tableView.makeView(withIdentifier: id, owner: nil) as? TextCellView ?? TextCellView(identifier: id)
        switch id {
        case Column.author: cell.set(commit.author.name, token: .textSecondary)
        case Column.date: cell.set(LogFormatting.shortDate(commit.author.timestamp), token: .textSecondary)
        default: cell.set(commit.id.short(), token: .textSecondary, monospaced: true)
        }
        return cell
    }

    public func tableViewSelectionDidChange(_ notification: Notification) {
        // Выбор, который ставит перестройка таблицы, — не выбор пользователя.
        guard !isRestoringSelection else { return }
        let count = model.visible.count
        let ids = tableView.selectedRowIndexes.filter { $0 < count }.map { model.commit(atRow: $0).id }
        let row = tableView.selectedRow
        let primary = row >= 0 && row < count ? model.commit(atRow: row).id : nil
        guard Set(ids) != Set(model.selectedIDs) || primary != model.selection else { return }
        model.select(ids: ids, primary: primary)
    }

    public func menuNeedsUpdate(_ menu: NSMenu) {
        let enabled = targetCommit != nil && !model.isPerformingAction
        let single = enabled && !model.hasMultipleSelection
        for item in menu.items {
            switch item.action {
            case #selector(copyHash(_:)): item.isEnabled = enabled
            case #selector(squashCommits(_:)):
                switch model.squashPlan {
                case .success:
                    item.isEnabled = enabled
                    item.toolTip = nil
                case .failure(let reason):
                    item.isEnabled = false
                    item.toolTip = reason.explanation
                }
            default: item.isEnabled = single
            }
        }
    }
}

/// Строка «граф + метки ссылок + заголовок».
final class SubjectCellView: NSTableCellView {
    private let graph = GraphCellView()
    private let label = NSTextField(labelWithString: "")
    private var graphWidth: NSLayoutConstraint!

    init(identifier: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        self.identifier = identifier
        // Одна строка: метки ссылок и заголовок не переносятся, хвост обрезается многоточием,
        // высота строки таблицы не меняется.
        label.lineBreakMode = .byTruncatingTail
        label.usesSingleLineMode = true
        label.maximumNumberOfLines = 1
        label.cell?.wraps = false
        label.cell?.truncatesLastVisibleLine = true
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        for view in [graph, label] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        graphWidth = graph.widthAnchor.constraint(equalToConstant: 0)
        NSLayoutConstraint.activate([
            graph.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            graph.topAnchor.constraint(equalTo: topAnchor),
            graph.bottomAnchor.constraint(equalTo: bottomAnchor),
            graphWidth,
            label.leadingAnchor.constraint(equalTo: graph.trailingAnchor, constant: 4),
            label.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -4),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func configure(commit: Commit, graphRow: GraphRow?, graphWidth: CGFloat, refs: [Ref]) {
        graph.row = graphRow
        graph.isMerge = commit.isMerge
        graph.isHidden = graphRow == nil
        self.graphWidth.constant = graphWidth
        label.attributedStringValue = Self.title(commit: commit, refs: refs)
        // Полное сообщение — системной подсказкой при наведении и удержании мыши.
        toolTip = commit.fullMessage
        label.toolTip = toolTip
    }

    /// Метки ссылок и первая строка заголовка. Без стиля абзаца attributed string
    /// переносится по словам — стиль задаёт обрезку хвоста.
    static func title(commit: Commit, refs: [Ref]) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        let text = NSMutableAttributedString()
        for ref in refs.sorted(by: Self.refOrder) {
            let token: ThemeToken = ref.isHead ? .accent : ref.kind == .tag ? .statusWarning
                : ref.kind == .remoteBranch ? .fileStatusRenamed : .fileStatusAdded
            text.append(NSAttributedString(string: ref.shortName + "  ", attributes: [
                .font: NSFont.systemFont(ofSize: 11, weight: .semibold), .foregroundColor: NSColor.theme(token),
            ]))
        }
        text.append(NSAttributedString(string: commit.summaryLine, attributes: [
            .font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.theme(.textPrimary),
        ]))
        text.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: 0, length: text.length))
        return text
    }

    private static func refOrder(_ lhs: Ref, _ rhs: Ref) -> Bool {
        func rank(_ ref: Ref) -> Int {
            ref.isHead ? 0 : ref.kind == .localBranch ? 1 : ref.kind == .remoteBranch ? 2 : 3
        }
        return (rank(lhs), lhs.fullName) < (rank(rhs), rhs.fullName)
    }
}

/// Текстовая ячейка (автор, дата, хэш).
private final class TextCellView: NSTableCellView {
    private let label = NSTextField(labelWithString: "")

    init(identifier: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        self.identifier = identifier
        label.lineBreakMode = .byTruncatingTail
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        textField = label
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            label.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -4),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func set(_ text: String, token: ThemeToken, monospaced: Bool = false) {
        label.stringValue = text
        label.textColor = .theme(token)
        label.font = monospaced ? .monospacedSystemFont(ofSize: 11, weight: .regular) : .systemFont(ofSize: 11)
    }
}
