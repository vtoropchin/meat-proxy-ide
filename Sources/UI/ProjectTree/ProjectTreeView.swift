import AppKit
import Core
import Observation

extension PanelDescriptor {
    /// Панель Project (слева): дерево файлов проекта. `makeTree` собирается в Main
    /// (чтение каталогов и правила игнорирования — адаптеры, UI их не видит).
    public static func projectTree(makeTree: @escaping @MainActor (ProjectContext) -> ProjectTree) -> PanelDescriptor {
        var descriptor = PanelDescriptor(id: .project, title: String(localized: "Project", table: "UIWorkspace", comment: "Tool window title"), zone: .left, order: 100, symbol: "folder") { context in
            ProjectTreeView(context: context, tree: makeTree(context))
        }
        descriptor.headerActions = [
            PanelHeaderAction(
                id: "selectOpenedFile", symbol: "scope", title: String(localized: "Select Opened File", table: "UIWorkspace", comment: "Command"), command: .selectOpenedFile,
                perform: { $0.selectOpenedFile() })
        ]
        return descriptor
    }
}

/// Цвет имени файла по статусу VCS.
extension FileTreeStatus {
    var colorToken: ThemeToken {
        switch self {
        case .unchanged: .textPrimary
        case .modified: .fileStatusModified
        case .added: .fileStatusAdded
        case .renamed: .fileStatusRenamed
        case .untracked: .fileStatusUntracked
        case .deleted: .fileStatusDeleted
        case .conflicted: .fileStatusConflicted
        case .ignored: .fileStatusIgnored
        }
    }
}

/// Дерево проекта: `NSOutlineView` над `ProjectTree` с ленивой загрузкой каталогов.
///
/// Обновляется от наблюдателя файлов окна (`context.watcher`), цвета — от снимка статуса
/// `context.repository?.status`. Двойной щелчок, Return и ⌘↓ открывают файл через
/// `context.openFile`; контекстное меню — Open in Browser (HTML), Reveal in Finder,
/// копирование пути, показ игнорируемых файлов.
@MainActor
final class ProjectTreeView: NSView, NSOutlineViewDataSource, NSOutlineViewDelegate, NSMenuDelegate {
    let context: ProjectContext
    let tree: ProjectTree
    let outlineView = ProjectOutlineView()
    private let scrollView = NSScrollView()
    private(set) var statusMap = FileStatusMap()
    private var changesTask: Task<Void, Never>?
    private var activationObserver: (any NSObjectProtocol)?
    private var isRefreshing = false
    /// Подтверждение Rollback (⌥⌘Z); тесты подменяют диалог.
    var confirmRollback: @MainActor ([RepoPath], NSWindow?) async -> Bool = RollbackConfirmation.ask
    /// Буфер обмена файловых операций; тесты подставляют свой.
    var pasteboard = NSPasteboard.general
    /// Диалоги файловых операций; тесты подменяют до первой операции.
    lazy var fileOperationPrompts: any FileOperationPrompting = FileOperationDialogs { [weak self] in self?.window }
    /// Файловые операции окна; `nil` — порт не подключён, команды недоступны.
    lazy var fileOperations: ProjectFileOperations? = context.fileOperating.map {
        ProjectFileOperations(root: tree.root, files: $0, editor: context.editor, prompts: fileOperationPrompts)
    }
    /// Последняя запущенная файловая операция.
    var fileTask: Task<Void, Never>?

    init(context: ProjectContext, tree: ProjectTree) {
        self.context = context
        self.tree = tree
        super.init(frame: NSRect(x: 0, y: 0, width: 280, height: 400))
        setUpOutline()
        statusMap = FileStatusMap(context.repository?.status)
        observeStatus()
        subscribeToChanges()
        context.projectTreeReveal = { [weak self] path in self?.startReveal(path) }
        Task {
            await loadRoot()
            if let path = context.pendingTreeReveal {
                context.pendingTreeReveal = nil
                await reveal(path)
            }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    // MARK: Загрузка и обновление

    /// Первое чтение корня; корень показывается раскрытым.
    func loadRoot() async {
        await tree.load(tree.rootNode)
        outlineView.reloadData()
        outlineView.expandItem(tree.rootNode)
    }

    private var revealTask: Task<Void, Never>?

    func startReveal(_ path: RepoPath) {
        revealTask?.cancel()
        revealTask = Task { await reveal(path) }
    }

    /// Select Opened File: раскрыть предков `path`, выбрать строку (ближайшего существующего
    /// предка, если пути нет), прокрутить к ней и отдать фокус дереву.
    func reveal(_ path: RepoPath) async {
        guard let target = await tree.reveal(path) else {
            NSSound.beep()
            return
        }
        guard !Task.isCancelled else { return }
        if !outlineView.isItemExpanded(tree.rootNode) { outlineView.reloadData() }
        for directory in target.expand {
            outlineView.reloadItem(directory, reloadChildren: true)
            outlineView.expandItem(directory)
        }
        let row = outlineView.row(forItem: target.node)
        guard row >= 0 else {
            NSSound.beep()
            return
        }
        // Панель могла только что открыться: к окну вью подключается на следующем ходу.
        if window == nil { await Task.yield() }
        outlineView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        outlineView.scrollRowToVisible(row)
        outlineView.window?.makeFirstResponder(outlineView)
    }

    /// Перерисовать каталоги, содержимое которых изменилось (родители раньше детей).
    func reload(_ nodes: [ProjectTreeNode]) {
        for node in nodes {
            outlineView.reloadItem(node, reloadChildren: true)
        }
    }

    /// Загрузить каталог при раскрытии и показать его содержимое.
    func expand(_ node: ProjectTreeNode) async {
        guard !node.isLoaded else { return }
        await tree.load(node)
        outlineView.reloadItem(node, reloadChildren: true)
    }

    private func subscribeToChanges() {
        guard let stream = context.watcher?.changes() else { return }
        changesTask = Task { [weak self] in
            for await change in stream {
                guard let self else { return }
                reload(await tree.apply(change))
            }
        }
    }

    /// Снимок статуса изменился — перекрасить видимые строки.
    private func observeStatus() {
        withObservationTracking {
            _ = context.repository?.status
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.statusMap = FileStatusMap(self.context.repository?.status)
                self.refreshVisibleRows()
                self.observeStatus()
            }
        }
    }

    func refreshVisibleRows() {
        outlineView.enumerateAvailableRowViews { rowView, row in
            guard let node = self.outlineView.item(atRow: row) as? ProjectTreeNode,
                  let cell = rowView.view(atColumn: 0) as? ProjectTreeCellView else { return }
            cell.configure(node, status: self.status(of: node))
        }
    }

    func status(of node: ProjectTreeNode) -> FileTreeStatus {
        node.isIgnored ? .ignored : statusMap.status(of: node.path, isDirectory: node.isDirectory)
    }

    /// Возврат к окну: события игнорируемых путей наблюдатель не передаёт, а наблюдение могло
    /// не запуститься — загруженные каталоги сверяются с диском.
    private func refreshOnActivation() {
        guard !isRefreshing, tree.rootNode.isLoaded else { return }
        isRefreshing = true
        Task {
            reload(await tree.refreshLoaded())
            isRefreshing = false
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let activationObserver { NotificationCenter.default.removeObserver(activationObserver) }
        activationObserver = nil
        guard let window else {
            return
        }
        activationObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didBecomeKeyNotification, object: window, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshOnActivation() }
        }
    }

    // MARK: Действия

    /// Узлы, к которым относится действие: строка под контекстным меню (вместе с выделением,
    /// если она в нём) либо выделение.
    var actionNodes: [ProjectTreeNode] {
        let clicked = outlineView.clickedRow
        let rows: IndexSet
        if clicked >= 0, !outlineView.selectedRowIndexes.contains(clicked) {
            rows = IndexSet(integer: clicked)
        } else {
            rows = outlineView.selectedRowIndexes
        }
        return rows.compactMap { outlineView.item(atRow: $0) as? ProjectTreeNode }
    }

    /// Открыть файлы в редакторе; каталог — раскрыть или свернуть.
    func open(_ nodes: [ProjectTreeNode]) {
        for node in nodes {
            if node.isDirectory {
                if outlineView.isItemExpanded(node) {
                    outlineView.collapseItem(node)
                } else {
                    outlineView.expandItem(node)
                }
            } else {
                context.openFile(node.path)
            }
        }
    }

    @objc func openAction(_ sender: Any?) { open(actionNodes) }

    @objc func doubleClickAction(_ sender: Any?) {
        guard outlineView.clickedRow >= 0, let node = outlineView.item(atRow: outlineView.clickedRow) as? ProjectTreeNode else { return }
        open([node])
    }

    @objc func revealInFinder(_ sender: Any?) {
        let urls = actionNodes.map { URL(fileURLWithPath: tree.absolutePath(of: $0)) }
        guard !urls.isEmpty else { return }
        NSWorkspace.shared.activateFileViewerSelecting(urls)
    }

    @objc func copyPath(_ sender: Any?) {
        copyToPasteboard(actionNodes.map { tree.absolutePath(of: $0) })
    }

    @objc func copyRelativePath(_ sender: Any?) {
        copyToPasteboard(actionNodes.map { $0.isRoot ? "." : $0.path.rawValue })
    }

    @objc func toggleShowIgnored(_ sender: Any?) {
        tree.showIgnored.toggle()
        outlineView.reloadItem(tree.rootNode, reloadChildren: true)
    }

    private func copyToPasteboard(_ lines: [String]) {
        guard !lines.isEmpty else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(lines.joined(separator: "\n"), forType: .string)
    }

    // MARK: NSMenuDelegate

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let nodes = actionNodes
        if !nodes.isEmpty {
            if nodes.contains(where: { !$0.isDirectory }) {
                menu.addItem(item(String(localized: "Open", table: "UIWorkspace", comment: "Context menu item"), #selector(openAction(_:))))
                if !htmlPaths.isEmpty {
                    menu.addItem(openInBrowserItem())
                }
                menu.addItem(.separator())
            }
            addFileOperationItems(to: menu, hasSelection: true)
            if diffPath != nil || canRollback {
                menu.addItem(item(String(localized: "Show Diff", table: "UIWorkspace", comment: "Context menu item"), #selector(showDiff(_:)), key: "d", modifiers: .command))
                menu.addItem(item(String(localized: "Rollback…", table: "UIWorkspace", comment: "Context menu item"), #selector(rollbackSelected(_:)), key: "z", modifiers: [.command, .option]))
                menu.addItem(.separator())
            }
            menu.addItem(item(String(localized: "Reveal in Finder", table: "UIWorkspace", comment: "Context menu item"), #selector(revealInFinder(_:))))
            menu.addItem(item(String(localized: "Copy Path", table: "UIWorkspace", comment: "Context menu item"), #selector(copyPath(_:)), key: "c", modifiers: [.command, .shift]))
            menu.addItem(item(String(localized: "Copy Relative Path", table: "UIWorkspace", comment: "Context menu item"), #selector(copyRelativePath(_:)), key: "c", modifiers: [.command, .shift, .option]))
            menu.addItem(.separator())
        } else {
            addFileOperationItems(to: menu, hasSelection: false)
        }
        let ignored = item(String(localized: "Show Ignored Files", table: "UIWorkspace", comment: "Context menu item"), #selector(toggleShowIgnored(_:)))
        ignored.state = tree.showIgnored ? .on : .off
        menu.addItem(ignored)
    }

    /// Выбранные HTML-файлы — для «Open in Browser».
    private var htmlPaths: [RepoPath] {
        actionNodes.filter { !$0.isDirectory && HTMLFile.matches($0.path) }.map(\.path)
    }

    private func openInBrowserItem() -> NSMenuItem {
        let submenu = NSMenu(title: Command.openInBrowserTitle)
        // Без сочетания: ⌥F2 в меню View действует на вкладку редактора, не на выделение дерева.
        submenu.addItem(item(String(localized: "Default Browser", table: "UIWorkspace", comment: "Menu item"), #selector(openInBrowser(_:))))
        for browser in context.browserOpening.installedBrowsers {
            let entry = item(browser.name, #selector(openInBrowser(_:)))
            entry.representedObject = browser
            entry.image = BrowserIcon.image(for: browser)
            submenu.addItem(entry)
        }
        let host = NSMenuItem(title: Command.openInBrowserTitle, action: nil, keyEquivalent: "")
        host.submenu = submenu
        return host
    }

    @objc func openInBrowser(_ sender: NSMenuItem) {
        context.openInBrowser(htmlPaths, in: sender.representedObject as? WebBrowser)
    }

    private func item(_ title: String, _ action: Selector, key: String = "", modifiers: NSEvent.ModifierFlags = []) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = modifiers
        item.target = self
        return item
    }

    // MARK: NSOutlineViewDataSource

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        guard let node = item as? ProjectTreeNode else { return tree.rootNode.isLoaded ? 1 : 0 }
        return tree.children(of: node)?.count ?? 0
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        guard let node = item as? ProjectTreeNode else { return tree.rootNode }
        return tree.children(of: node)![index]
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        (item as? ProjectTreeNode)?.isDirectory ?? false
    }

    // MARK: NSOutlineViewDelegate

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let node = item as? ProjectTreeNode else { return nil }
        let cell = outlineView.makeView(withIdentifier: ProjectTreeCellView.identifier, owner: nil) as? ProjectTreeCellView
            ?? ProjectTreeCellView()
        cell.configure(node, status: status(of: node))
        return cell
    }

    func outlineViewItemWillExpand(_ notification: Notification) {
        guard let node = notification.userInfo?["NSObject"] as? ProjectTreeNode, !node.isLoaded else { return }
        Task { await expand(node) }
    }

    // MARK: Внешний вид

    private func setUpOutline() {
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("name"))
        column.resizingMask = .autoresizingMask
        outlineView.addTableColumn(column)
        outlineView.outlineTableColumn = column
        outlineView.headerView = nil
        outlineView.style = .plain
        outlineView.rowHeight = 22
        outlineView.indentationPerLevel = 14
        outlineView.backgroundColor = .theme(.panelBackground)
        outlineView.allowsMultipleSelection = true
        outlineView.autoresizesOutlineColumn = false
        outlineView.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        outlineView.dataSource = self
        outlineView.delegate = self
        outlineView.target = self
        outlineView.doubleAction = #selector(doubleClickAction(_:))
        outlineView.onOpen = { [weak self] in self?.openAction(nil) }
        outlineView.onDelete = { [weak self] in self?.deleteTreeItems(nil) }
        outlineView.onCopyPath = { [weak self] in self?.copyPath(nil) }
        outlineView.onCopyRelativePath = { [weak self] in self?.copyRelativePath(nil) }
        let menu = NSMenu()
        menu.delegate = self
        outlineView.menu = menu
        outlineView.setAccessibilityLabel(String(localized: "Project", table: "UIWorkspace", comment: "Tool window title"))

        scrollView.documentView = outlineView
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = true
        scrollView.backgroundColor = .theme(.panelBackground)
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(scrollView)
        NSLayoutConstraint.activate([
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }
}

/// Outline с командами с клавиатуры: Return/Enter и ⌘↓ (Jump to Source) открывают файл, ⌫ и ⌦ удаляют,
/// ⇧⌘C и ⌥⇧⌘C копируют путь (как в контекстном меню).
final class ProjectOutlineView: NSOutlineView {
    var onOpen: () -> Void = {}
    var onDelete: () -> Void = {}
    var onCopyPath: () -> Void = {}
    var onCopyRelativePath: () -> Void = {}

    override func keyDown(with event: NSEvent) {
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        switch (event.keyCode, modifiers.subtracting([.numericPad, .function])) {
        case (36, []), (76, []), (125, [.command]):
            onOpen()
        // ⌫ и ⌦ (fn⌫) — здесь, а не в меню: пункт меню с ⌫ глотал бы Backspace в редакторе.
        case (51, []), (117, []):
            if !event.isARepeat { onDelete() }
        default:
            guard !handleTreeArrow(event, isLoading: { ($0 as? ProjectTreeNode)?.isLoaded == false }) else { return }
            super.keyDown(with: event)
        }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard window?.firstResponder === self else { return super.performKeyEquivalent(with: event) }
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard event.charactersIgnoringModifiers?.lowercased() == "c" else { return super.performKeyEquivalent(with: event) }
        switch modifiers {
        case [.command, .shift]:
            onCopyPath()
            return true
        case [.command, .shift, .option]:
            onCopyRelativePath()
            return true
        default:
            return super.performKeyEquivalent(with: event)
        }
    }
}

/// Строка дерева: значок и имя в цвете статуса.
final class ProjectTreeCellView: NSTableCellView {
    static let identifier = NSUserInterfaceItemIdentifier("ProjectTreeCell")

    private static let folderImage = NSImage(systemSymbolName: "folder.fill", accessibilityDescription: String(localized: "Folder", table: "UIWorkspace", comment: "Accessibility description of an icon"))
    private static let fileImage = NSImage(systemSymbolName: "doc", accessibilityDescription: String(localized: "File", table: "UIWorkspace", comment: "Accessibility description of an icon"))

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 200, height: 22))
        identifier = Self.identifier
        let image = NSImageView()
        image.translatesAutoresizingMaskIntoConstraints = false
        image.imageScaling = .scaleProportionallyDown
        let text = NSTextField(labelWithString: "")
        text.translatesAutoresizingMaskIntoConstraints = false
        text.font = .systemFont(ofSize: 13)
        text.lineBreakMode = .byTruncatingMiddle
        addSubview(image)
        addSubview(text)
        imageView = image
        textField = text
        NSLayoutConstraint.activate([
            image.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            image.centerYAnchor.constraint(equalTo: centerYAnchor),
            image.widthAnchor.constraint(equalToConstant: 16),
            image.heightAnchor.constraint(equalToConstant: 16),
            text.leadingAnchor.constraint(equalTo: image.trailingAnchor, constant: 5),
            text.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -4),
            text.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func configure(_ node: ProjectTreeNode, status: FileTreeStatus) {
        textField?.stringValue = node.name
        textField?.textColor = .theme(status.colorToken)
        imageView?.image = node.isDirectory ? Self.folderImage : Self.fileImage
        imageView?.contentTintColor = .theme(node.isDirectory ? .textSecondary : .textDisabled)
        toolTip = node.isRoot ? nil : node.path.rawValue
    }
}

// MARK: - Show Diff и Rollback (⌘D, ⌥⌘Z)

extension ProjectTreeView: ChangeActions, NSMenuItemValidation {
    /// Первый выбранный файл с локальными изменениями — для Show Diff.
    var diffPath: RepoPath? {
        actionNodes.first { !$0.isDirectory && ChangeDiffWindows.source(for: $0.path, in: context.repository?.status) != nil }?
            .path
    }

    /// Есть ли среди выбранного (файлы и каталоги) что вернуть к HEAD.
    var canRollback: Bool {
        !RollbackChanges.entries(for: actionNodes.map(\.path), in: context.repository?.status).isEmpty
    }

    @objc func showDiff(_ sender: Any?) {
        guard let path = diffPath else { return }
        ChangeDiffWindows.show(path, in: context, projectWindow: window)
    }

    @objc func rollbackSelected(_ sender: Any?) {
        let paths = actionNodes.map(\.path)
        guard canRollback else { return }
        let context = context
        let window = window
        let confirm = confirmRollback
        Task { await RollbackConfirmation.rollback(paths, in: context, window: window, confirm: confirm) }
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if let enabled = isFileActionEnabled(menuItem) { return enabled }
        return switch menuItem.action {
        case #selector(showDiff(_:)): diffPath != nil
        case #selector(rollbackSelected(_:)): canRollback
        default: true
        }
    }
}
