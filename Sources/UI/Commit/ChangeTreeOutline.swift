import AppKit
import Core

/// Элемент `NSOutlineView` для узла дерева изменений. Объекты переиспользуются по `id`
/// между обновлениями: так сохраняются раскрытие и выделение.
@MainActor
final class ChangeTreeItem: NSObject {
    let id: String
    var node: ChangeTreeNode
    var children: [ChangeTreeItem] = []

    init(node: ChangeTreeNode) {
        id = node.id
        self.node = node
    }
}

/// Строка дерева: флажок, значок, имя и пояснение.
@MainActor
final class ChangeTreeCellView: NSTableCellView {
    static let identifier = NSUserInterfaceItemIdentifier("ChangeTreeCell")
    /// Подсказка и название для VoiceOver у флажка без текста (как у пункта контекстного меню).
    static let checkboxToolTip = String(localized: "Include in Commit", table: "UIGit", comment: "Checkbox tooltip in the changes tree")

    let checkbox = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    let icon = NSImageView()
    let title = NSTextField(labelWithString: "")
    let detail = NSTextField(labelWithString: "")
    var onToggle: (() -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        identifier = Self.identifier
        checkbox.allowsMixedState = true
        checkbox.target = self
        checkbox.action = #selector(toggled(_:))
        checkbox.toolTip = Self.checkboxToolTip
        checkbox.setAccessibilityLabel(Self.checkboxToolTip)
        icon.imageScaling = .scaleProportionallyDown
        title.lineBreakMode = .byTruncatingMiddle
        title.font = .systemFont(ofSize: 13)
        detail.font = .systemFont(ofSize: 11)
        detail.textColor = .theme(.textSecondary)
        detail.lineBreakMode = .byTruncatingHead
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        detail.setContentCompressionResistancePriority(.defaultLow - 1, for: .horizontal)
        textField = title
        imageView = icon
        let stack = NSStackView(views: [checkbox, icon, title, detail])
        stack.orientation = .horizontal
        stack.spacing = 4
        stack.alignment = .centerY
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -4),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 16),
            icon.heightAnchor.constraint(equalToConstant: 16),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    @objc private func toggled(_ sender: NSButton) {
        onToggle?()
    }

    func configure(_ node: ChangeTreeNode, state: SelectionState) {
        checkbox.state = switch state {
        case .on: .on
        case .off: .off
        case .mixed: .mixed
        }
        checkbox.isEnabled = node.group.isSelectable
        title.stringValue = node.title
        switch node.kind {
        case .group:
            title.font = .systemFont(ofSize: 13, weight: .semibold)
            title.textColor = .theme(.textPrimary)
            icon.image = NSImage(systemSymbolName: node.group == .conflicts ? "exclamationmark.triangle" : "tray.full",
                                 accessibilityDescription: nil)
            icon.contentTintColor = .theme(.textSecondary)
            detail.stringValue = Self.count(node.files.count)
        case .directory:
            title.font = .systemFont(ofSize: 13)
            title.textColor = .theme(.textPrimary)
            icon.image = NSImage(systemSymbolName: "folder", accessibilityDescription: nil)
            icon.contentTintColor = .theme(.textSecondary)
            detail.stringValue = Self.count(node.files.count)
        case .file(let entry, let status):
            title.font = .systemFont(ofSize: 13)
            title.textColor = .theme(Self.token(for: status))
            icon.image = NSImage(systemSymbolName: "doc", accessibilityDescription: nil)
            icon.contentTintColor = .theme(Self.token(for: status))
            detail.stringValue = entry.originalPath.map { "← \($0.rawValue)" } ?? ""
        }
        setAccessibilityLabel("\(node.title), \(detail.stringValue)")
    }

    static func token(for status: CommitFileStatus) -> ThemeToken {
        switch status {
        case .modified: .fileStatusModified
        case .added: .fileStatusAdded
        case .deleted: .fileStatusDeleted
        case .renamed: .fileStatusRenamed
        case .untracked: .fileStatusUntracked
        case .conflicted: .fileStatusConflicted
        }
    }

    private static func count(_ files: Int) -> String {
        files == 1 ? String(localized: "1 file", table: "UIGit", comment: "Number of files, exactly one") : String(localized: "\(files) files", table: "UIGit", comment: "Number of files")
    }
}

/// Источник данных и делегат дерева изменений панели коммита.
@MainActor
final class ChangeTreeOutline: NSObject, NSOutlineViewDataSource, NSOutlineViewDelegate {
    let outlineView = ChangeOutlineView()
    private let workflow: CommitWorkflow
    private var roots: [ChangeTreeItem] = []
    private var items: [String: ChangeTreeItem] = [:]
    /// Свёрнутые пользователем узлы; новые узлы раскрыты.
    private var collapsed: Set<String> = []
    private var isReloading = false

    /// Пользователь сменил выделение строк.
    var onSelectionChange: (() -> Void)?
    /// Двойной щелчок или Enter по файлу.
    var onOpen: (() -> Void)?

    init(workflow: CommitWorkflow) {
        self.workflow = workflow
        super.init()
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("name"))
        column.resizingMask = .autoresizingMask
        outlineView.addTableColumn(column)
        outlineView.outlineTableColumn = column
        outlineView.headerView = nil
        outlineView.rowHeight = 22
        outlineView.indentationPerLevel = 14
        outlineView.allowsMultipleSelection = true
        outlineView.backgroundColor = .theme(.panelBackground)
        outlineView.style = .plain
        outlineView.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        outlineView.dataSource = self
        outlineView.delegate = self
        outlineView.target = self
        outlineView.doubleAction = #selector(doubleClicked(_:))
        outlineView.setAccessibilityLabel(String(localized: "Changes", table: "UIGit", comment: "Accessibility label of the changes tree"))
        outlineView.onToggleSelected = { [weak self] in self?.toggleSelected() }
        outlineView.onOpen = { [weak self] in self?.onOpen?() }
    }

    /// Перестроить дерево из модели, сохранив раскрытие и выделение.
    func reload() {
        let selectedIDs = Set(selectedItems.map(\.id))
        var next: [String: ChangeTreeItem] = [:]
        func make(_ node: ChangeTreeNode) -> ChangeTreeItem {
            let item = items[node.id] ?? ChangeTreeItem(node: node)
            item.node = node
            item.children = node.children.map(make)
            next[node.id] = item
            return item
        }
        roots = workflow.tree.map(make)
        items = next
        isReloading = true
        outlineView.reloadData()
        for item in roots { expand(item) }
        let rows = IndexSet(selectedIDs.compactMap { items[$0] }.map { outlineView.row(forItem: $0) }.filter { $0 >= 0 })
        outlineView.selectRowIndexes(rows, byExtendingSelection: false)
        isReloading = false
    }

    /// Обновить только флажки (выбор поменялся, дерево то же).
    func refreshCheckboxes() {
        outlineView.enumerateAvailableRowViews { rowView, row in
            guard let cell = rowView.view(atColumn: 0) as? ChangeTreeCellView,
                let item = self.outlineView.item(atRow: row) as? ChangeTreeItem
            else { return }
            cell.configure(item.node, state: self.workflow.state(of: item.node))
        }
    }

    private func expand(_ item: ChangeTreeItem) {
        guard !item.children.isEmpty, !collapsed.contains(item.id) else { return }
        outlineView.expandItem(item)
        item.children.forEach(expand)
    }

    func expandAll() {
        collapsed.removeAll()
        roots.forEach(expand)
    }

    func collapseAll() {
        for item in roots {
            collapsed.insert(item.id)
            outlineView.collapseItem(item, collapseChildren: true)
        }
    }

    var selectedItems: [ChangeTreeItem] {
        outlineView.selectedRowIndexes.compactMap { outlineView.item(atRow: $0) as? ChangeTreeItem }
    }

    /// Файлы выделенных строк (каталог и группа — все их файлы), без повторов, по порядку.
    var selectedFiles: [RepoPath] {
        var seen = Set<RepoPath>()
        return selectedItems.flatMap(\.node.files).filter { seen.insert($0).inserted }
    }

    /// Выделенный файл (первый, если выделено несколько).
    var selectedEntry: StatusEntry? {
        selectedItems.lazy.compactMap(\.node.entry).first
    }

    /// Файлы дерева в порядке показа: видимые листья сверху вниз (файлы в свёрнутых каталогах
    /// не в счёте).
    var visibleEntries: [StatusEntry] {
        (0..<outlineView.numberOfRows).compactMap { (outlineView.item(atRow: $0) as? ChangeTreeItem)?.node.entry }
    }

    /// Сосед файла `path` среди видимых; `nil` — край списка или файла не видно.
    func neighbor(of path: RepoPath, direction: DiffStepDirection) -> StatusEntry? {
        let entries = visibleEntries
        guard let next = DiffFileStepping.neighbor(of: path, in: entries.map(\.path), direction: direction) else {
            return nil
        }
        return entries.first { $0.path == next }
    }

    /// Выделить файл и показать строку; фокус остаётся где был (в окне диффа).
    func select(_ entry: StatusEntry) {
        let row = (0..<outlineView.numberOfRows).first {
            (outlineView.item(atRow: $0) as? ChangeTreeItem)?.node.entry?.path == entry.path
        }
        guard let row else { return }
        outlineView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        outlineView.scrollRowToVisible(row)
    }

    private func toggleSelected() {
        let nodes = selectedItems.map(\.node).filter(\.group.isSelectable)
        guard !nodes.isEmpty else { return }
        let paths = nodes.flatMap(\.files)
        workflow.setIncluded(paths, workflow.inclusion.state(of: paths) != .on)
    }

    @objc private func doubleClicked(_ sender: Any?) {
        guard outlineView.clickedRow >= 0, let item = outlineView.item(atRow: outlineView.clickedRow) as? ChangeTreeItem else {
            return
        }
        if item.node.entry != nil {
            onOpen?()
        } else if outlineView.isItemExpanded(item) {
            outlineView.collapseItem(item)
        } else {
            outlineView.expandItem(item)
        }
    }

    // MARK: NSOutlineViewDataSource

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        (item as? ChangeTreeItem)?.children.count ?? roots.count
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        (item as? ChangeTreeItem)?.children[index] ?? roots[index]
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        !((item as? ChangeTreeItem)?.children.isEmpty ?? true)
    }

    // MARK: NSOutlineViewDelegate

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let item = item as? ChangeTreeItem else { return nil }
        let cell = outlineView.makeView(withIdentifier: ChangeTreeCellView.identifier, owner: nil) as? ChangeTreeCellView
            ?? ChangeTreeCellView(frame: .zero)
        cell.configure(item.node, state: workflow.state(of: item.node))
        cell.onToggle = { [weak self, weak item] in
            guard let self, let item else { return }
            self.workflow.toggle(item.node)
        }
        return cell
    }

    func outlineViewItemDidCollapse(_ notification: Notification) {
        guard !isReloading, let item = notification.userInfo?["NSObject"] as? ChangeTreeItem else { return }
        collapsed.insert(item.id)
    }

    func outlineViewItemDidExpand(_ notification: Notification) {
        guard !isReloading, let item = notification.userInfo?["NSObject"] as? ChangeTreeItem else { return }
        collapsed.remove(item.id)
    }

    func outlineViewSelectionDidChange(_ notification: Notification) {
        guard !isReloading else { return }
        onSelectionChange?()
    }
}

/// Дерево с клавишами JetBrains: пробел — флажок выделенных строк, Enter — открыть дифф.
@MainActor
final class ChangeOutlineView: NSOutlineView {
    var onToggleSelected: (() -> Void)?
    var onOpen: (() -> Void)?

    override func keyDown(with event: NSEvent) {
        guard !handleTreeArrow(event) else { return }
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        switch event.charactersIgnoringModifiers {
        case " " where modifiers.isEmpty:
            onToggleSelected?()
        case "\r" where modifiers.isEmpty, "\u{3}" where modifiers.isEmpty:
            onOpen?()
        default:
            super.keyDown(with: event)
        }
    }
}
