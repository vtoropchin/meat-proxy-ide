import AppKit
import Core
import SwiftUI

extension PanelDescriptor {
    /// Панель Git log (снизу): заменяет заглушку `.gitLog`.
    public static var gitLogPanel: PanelDescriptor {
        PanelDescriptor(
            id: .gitLog, title: "Git", zone: .bottom, order: 200, symbol: "point.3.connected.trianglepath.dotted"
        ) { context in
            GitLogViewController(repository: context.repository, context: context).view
        }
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
    /// Первая раскладка с настоящей шириной: начальные доли таблицы, деталей и диффа.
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

/// Панель Git log: фильтры, таблица коммитов с графом (виртуализированная), детали
/// выбранного коммита и дифф файла. Данные и действия — `GitLogModel` (Core).
@MainActor
public final class GitLogViewController: NSObject {
    public let model: GitLogModel
    /// Вью панели. Держит контроллер сама (контроллер держит её слабо — без цикла ссылок).
    public var view: NSView { container ?? NSView() }
    private weak var container: GitLogContainerView?

    let tableView = NSTableView()
    let branchPopUp = NSPopUpButton(frame: .zero, pullsDown: false)
    let textField = NSSearchField()
    let authorField = NSSearchField()
    let statusLabel = NSTextField(labelWithString: "")
    private let diffController: DiffViewerController
    /// Сплит «таблица | детали и дифф».
    let splitView = NSSplitView()
    /// Вложенный сплит «список файлов | дифф»: его разделитель задаёт ширину списка.
    let detailsSplit = NSSplitView()
    /// Окно проекта: для окна диффа файла коммита (одно на проект). `nil` — окна нет.
    private weak var context: ProjectContext?
    private let defaults: UserDefaults
    /// Начальные доли уже заданы: дальше ширину списка файлов задаёт пользователь.
    private var didApplyInitialLayout = false

    /// Ширина списка файлов (детали коммита), заданная пользователем разделителем.
    static let filesWidthKey = "gitLog.filesListWidth"
    static let minFilesWidth: CGFloat = 200
    static let minDiffWidth: CGFloat = 200

    private enum Column {
        static let subject = NSUserInterfaceItemIdentifier("subject")
        static let author = NSUserInterfaceItemIdentifier("author")
        static let date = NSUserInterfaceItemIdentifier("date")
        static let hash = NSUserInterfaceItemIdentifier("hash")
    }

    static let rowHeight: CGFloat = 22

    public init(repository: Repository, context: ProjectContext? = nil, defaults: UserDefaults = .standard) {
        model = GitLogModel(repository: repository)
        diffController = DiffViewerController(reader: repository.reader)
        self.context = context
        self.defaults = defaults
        let container = GitLogContainerView()
        self.container = container
        super.init()
        container.wantsLayer = true
        container.controller = self
        buildViews()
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

        textField.placeholderString = "Text or hash"
        textField.controlSize = .small
        textField.font = .systemFont(ofSize: 11)
        textField.sendsSearchStringImmediately = false
        textField.target = self
        textField.action = #selector(filterChanged(_:))
        authorField.placeholderString = "Author"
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
            onSelectFile: { [weak self] id, path in self?.showDiff(commit: id, path: path) },
            onOpenFile: { [weak self] id, path in self?.openDiffWindow(commit: id, path: path) }))
        // Без ограничений от содержимого SwiftUI: идеальная ширина длинных путей не должна
        // задавать ширину списка — её задаёт разделитель. Минимум — своё ограничение ниже.
        details.sizingOptions = []
        diffController.view.showMessage("Select a file to view its changes")

        // Таблица | (список файлов | дифф). Разделитель вложенного сплита меняет ширину только
        // двух соседей: в одном сплите из трёх вью NSSplitView при любом сдвиге держит вью
        // с наибольшим holding priority (список файлов), и сдвигалась таблица.
        let inner = detailsSplit
        inner.isVertical = true
        inner.dividerStyle = .thin
        inner.addArrangedSubview(details)
        inner.addArrangedSubview(diffController.view)
        // При изменении ширины ужимается дифф, ширина списка файлов сохраняется.
        inner.setHoldingPriority(.defaultLow + 20, forSubviewAt: 0)
        inner.setHoldingPriority(.defaultLow + 10, forSubviewAt: 1)
        details.widthAnchor.constraint(greaterThanOrEqualToConstant: Self.minFilesWidth).isActive = true
        // Дифф не схлопывается: сохранённая ширина списка не может отнять у него всё место.
        diffController.view.widthAnchor.constraint(greaterThanOrEqualToConstant: Self.minDiffWidth).isActive = true
        NotificationCenter.default.addObserver(
            self, selector: #selector(splitViewDidResize(_:)), name: NSSplitView.didResizeSubviewsNotification,
            object: inner)

        let split = splitView
        split.isVertical = true
        split.dividerStyle = .thin
        split.addArrangedSubview(left)
        split.addArrangedSubview(inner)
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

    /// Начальные доли: таблица — половина, список файлов — сохранённая ширина (иначе 20 %),
    /// остальное — дифф.
    private func applyInitialLayout(width: CGFloat) {
        let tableWidth = (width * 0.5).rounded()
        let saved = defaults.double(forKey: Self.filesWidthKey)
        let filesWidth = max(Self.minFilesWidth, saved > 0 ? CGFloat(saved) : (width * 0.2).rounded())
        splitView.setPosition(tableWidth, ofDividerAt: 0)
        splitView.layoutSubtreeIfNeeded()
        detailsSplit.setPosition(filesWidth, ofDividerAt: 0)
        // Раскладка сейчас: её уведомления о размерах приходят до того, как ширина начнёт
        // сохраняться.
        detailsSplit.layoutSubtreeIfNeeded()
        didApplyInitialLayout = true
    }

    /// Признак перетаскивания разделителя пользователем в userInfo `didResizeSubviews`.
    /// Номер разделителя (`NSSplitViewDividerIndex`) AppKit присылает и при изменении
    /// размера окна или сплита, поэтому он не годится.
    static let userResizeKey = "NSSplitViewUserResizeKey"

    /// Ширина списка файлов запоминается, только когда пользователь тянет разделитель;
    /// изменение ширины окна, зоны или сдвиг разделителя таблицы её не меняют.
    @objc private func splitViewDidResize(_ notification: Notification) {
        guard didApplyInitialLayout, (notification.userInfo?[Self.userResizeKey] as? NSNumber)?.boolValue == true,
              let files = detailsSplit.arrangedSubviews.first
        else { return }
        let width = files.frame.width
        guard width >= Self.minFilesWidth, defaults.double(forKey: Self.filesWidthKey) != Double(width) else { return }
        defaults.set(Double(width), forKey: Self.filesWidthKey)
    }

    private func configureTable() {
        func column(_ id: NSUserInterfaceItemIdentifier, _ title: String, width: CGFloat) -> NSTableColumn {
            let column = NSTableColumn(identifier: id)
            column.title = title
            column.width = width
            return column
        }
        let subject = column(Column.subject, "Subject", width: 300)
        subject.minWidth = 120
        subject.resizingMask = [.autoresizingMask, .userResizingMask]
        tableView.addTableColumn(subject)
        tableView.addTableColumn(column(Column.author, "Author", width: 130))
        tableView.addTableColumn(column(Column.date, "Date", width: 120))
        tableView.addTableColumn(column(Column.hash, "Hash", width: 72))
        tableView.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        tableView.rowHeight = Self.rowHeight
        // Без зазора между строками: линии графа соседних строк смыкаются.
        tableView.intercellSpacing = NSSize(width: 0, height: 0)
        tableView.style = .plain
        tableView.backgroundColor = .theme(.panelBackground)
        tableView.gridStyleMask = []
        tableView.allowsMultipleSelection = false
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
        tableView.reloadData()
        // reloadData сохраняет номер выбранной строки, а не коммит: выбор ставится заново.
        // Отфильтрованный коммит остаётся в деталях, но чужая строка не подсвечивается.
        if let selection = model.selection, let row = model.row(of: selection) {
            tableView.selectRowIndexes([row], byExtendingSelection: false)
        } else {
            tableView.deselectAll(nil)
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
        if let error = model.actionError { return error.message.isEmpty ? "Action failed" : error.message }
        if let error = model.loadError { return error.message.isEmpty ? "Cannot read history" : error.message }
        if model.isLoading { return "Loading…" }
        if model.isPerformingAction { return "Working…" }
        let count = model.visible.count
        var text = "\(count) commit" + (count == 1 ? "" : "s")
        if model.isTruncated { text += " (first \(GitLogModel.commitLimit))" }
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
        let all = NSMenuItem(title: "All branches", action: nil, keyEquivalent: "")
        menu.addItem(all)
        var selected = all
        let branches = model.branches
        if !branches.isEmpty { menu.addItem(.separator()) }
        for ref in branches {
            let item = NSMenuItem(title: ref.shortName, action: nil, keyEquivalent: "")
            item.representedObject = ref.fullName
            menu.addItem(item)
            if ref.fullName == model.filter.branch { selected = item }
        }
        branchPopUp.menu = menu
        branchPopUp.select(selected)
    }

    // MARK: - Действия пользователя

    @objc private func branchChanged(_ sender: NSPopUpButton) {
        model.filter.branch = sender.selectedItem?.representedObject as? String
    }

    @objc private func filterChanged(_ sender: NSSearchField) {
        var filter = model.filter
        filter.text = textField.stringValue
        filter.author = authorField.stringValue
        model.filter = filter
    }

    private func showDiff(commit: ObjectID, path: RepoPath?) {
        guard let path else {
            diffController.view.showMessage("Select a file to view its changes")
            return
        }
        diffController.show(.commit(commit, path))
    }

    /// Двойной щелчок по файлу коммита: дифф в отдельном окне (одно на проект).
    func openDiffWindow(commit: ObjectID, path: RepoPath) {
        guard let context else { return }
        ChangeDiffWindows.showCommitFile(commit, path, in: context, projectWindow: view.window)
    }

    private func makeMenu() -> NSMenu {
        let menu = NSMenu()
        menu.delegate = self
        menu.addItem(withTitle: "Copy Revision Number", action: #selector(copyHash(_:)), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Checkout Revision", action: #selector(checkoutRevision(_:)), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Cherry-Pick", action: #selector(cherryPick(_:)), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Revert Commit", action: #selector(revertCommit(_:)), keyEquivalent: "").target = self
        return menu
    }

    /// Коммит под контекстным меню (щелчок правой кнопкой) или выбранный.
    private var targetCommit: Commit? {
        let row = tableView.clickedRow >= 0 ? tableView.clickedRow : tableView.selectedRow
        guard row >= 0, row < model.visible.count else { return nil }
        return model.commit(atRow: row)
    }

    @objc func copyHash(_ sender: Any?) {
        guard let commit = targetCommit else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(commit.id.hex, forType: .string)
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
        let row = tableView.selectedRow
        // Снятие подсветки при перестройке таблицы — не выбор пользователя.
        if row < 0, let selection = model.selection, model.row(of: selection) == nil { return }
        let id = row >= 0 && row < model.visible.count ? model.commit(atRow: row).id : nil
        guard id != model.selection else { return }
        model.select(id)
        diffController.view.showMessage("Select a file to view its changes")
    }

    public func menuNeedsUpdate(_ menu: NSMenu) {
        let enabled = targetCommit != nil && !model.isPerformingAction
        for item in menu.items { item.isEnabled = enabled }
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
