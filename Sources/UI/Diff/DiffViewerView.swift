import AppKit
import Core

/// Встраиваемый diff-вьюер: две панели с синхронной прокруткой (или unified), подсветка
/// изменений внутри строки, навигация по изменениям (F7 / ⇧F7) и флажки блоков для
/// частичного коммита. Данные получает готовым `DiffDocument`; загрузку через порт делает
/// `DiffViewerController`. Панели коммита, конфликтов и PR встраивают его как обычное `NSView`.
@MainActor
public final class DiffViewerView: NSView, NSMenuItemValidation {
    /// Вид показа; переключается и пользователем в заголовке.
    public var layoutMode: DiffLayout = .sideBySide {
        didSet {
            guard oldValue != layoutMode else { return }
            let topRow = topVisibleRow(in: oldValue)
            clickedRow = clickedRow.map { equivalentRow($0, from: oldValue, to: layoutMode) }
            layoutSegments.selectedSegment = layoutMode == .sideBySide ? 0 : 1
            applyDocument()
            alignColumnsToLeftPane()
            scroll(toRow: equivalentRow(topRow, from: oldValue, to: layoutMode), alignment: .top)
            onLayoutChange?(layoutMode)
        }
    }

    /// Показанный документ; `nil` — пусто или сообщение.
    public private(set) var document: DiffDocument?
    /// Подсветка синтаксиса текущего документа; `.none` — пока не пришла или её нет.
    public private(set) var syntax: DiffSyntaxHighlights = .none

    /// Выбранные для коммита строки. Меняется флажками; задаётся снаружи при показе.
    public var selection = DiffSelection() {
        didSet {
            guard oldValue != selection else { return }
            updateGutter()
        }
    }

    /// Показывать ли флажки блоков. Действует, только если документ поддерживает частичный выбор.
    public private(set) var isSelectionEnabled = false

    /// Текущий блок изменений (после F7 / ⇧F7).
    public private(set) var currentChange: Int? {
        didSet { updateNavigationState() }
    }

    /// Переход из диффа в файл (F4, кнопка «Jump to Source»); `nil` — встраивание его не
    /// поддерживает: кнопка и команда недоступны.
    public var sourceJump: DiffSourceJumpAction? {
        didSet { refreshSourceAvailability() }
    }

    /// Файл показанного диффа можно открыть: он есть на диске, дифф не бинарный.
    public private(set) var canJumpToSource = false {
        didSet {
            guard oldValue != canJumpToSource else { return }
            jumpButton.isEnabled = canJumpToSource
        }
    }

    /// Переход к соседнему файлу списка на краю диффа; `nil` — встраивание его не поддерживает
    /// (F7 на последнем изменении только сигналит).
    public var fileNavigation: DiffFileNavigation? {
        didSet { refreshFileNavigation() }
    }

    /// Показано «Loading…»: документ ещё придёт, шаги F7 / ⇧F7 ждут его.
    private var isLoading = false

    /// Направление, в котором переход к соседнему файлу взведён предыдущим нажатием.
    private var armed: DiffStepDirection?
    /// Сосед (`DiffFileNavigation.neighborID`), к которому взведён переход.
    private var armedNeighbor: String?
    /// Подсказка или сообщение о крае вместо счётчика в заголовке.
    private var statusMessage: String?
    /// Файл открыт переходом F7 / ⇧F7: на следующем показанном документе встать на первое
    /// (вперёд) или последнее (назад) изменение.
    private var pendingEntry: DiffStepDirection?

    /// Строка последнего щелчка мышью в тексте диффа (в текущем виде): от неё считается переход.
    private var clickedRow: Int?
    private var availabilityGeneration = 0

    /// Пользователь изменил выбор флажками.
    public var onSelectionChange: ((DiffSelection) -> Void)?
    /// Пользователь переключил вид.
    public var onLayoutChange: ((DiffLayout) -> Void)?

    private let metrics = DiffMetrics(font: .editor())
    private let colors = DiffColors()

    private let header = HeaderView()
    private let pathLabel = NSTextField(labelWithString: "")
    private let counterLabel = NSTextField(labelWithString: "")
    private let layoutSegments = NSSegmentedControl(
        labels: [
            String(localized: "Side-by-side", table: "UIGit", comment: "Diff mode: two columns"), String(localized: "Unified", table: "UIGit", comment: "Diff mode: one column"),
        ], trackingMode: .selectOne, target: nil, action: nil)
    private let previousButton = HoverIconButton()
    private let nextButton = HoverIconButton()
    private let jumpButton = HoverIconButton()
    private let messageLabel = NSTextField(labelWithString: "")

    private let leftScroll = NSScrollView()
    private let rightScroll = NSScrollView()
    private let leftPane: DiffPaneView
    private let rightPane: DiffPaneView
    private let gutter: DiffGutterView
    private var isSyncingScroll = false
    /// Горизонтальное смещение каждой панели в пределах её содержимого на момент последней
    /// прокрутки или раскладки: по нему отличается горизонтальная прокрутка от вертикальной.
    private var columnOffsets: [NSScrollView: CGFloat] = [:]
    nonisolated(unsafe) private var observers: [NSObjectProtocol] = []

    private static let headerHeight: CGFloat = 30

    public override init(frame frameRect: NSRect) {
        leftPane = DiffPaneView(metrics: metrics)
        rightPane = DiffPaneView(metrics: metrics)
        gutter = DiffGutterView(metrics: metrics)
        super.init(frame: frameRect)
        setUp()
    }

    public convenience init() {
        self.init(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    deinit {
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    public override var isFlipped: Bool { true }
    public override var acceptsFirstResponder: Bool { true }

    // MARK: Показ

    /// Показать документ. `selectionEnabled` — источник допускает выбор для коммита
    /// (`DiffSource.allowsSelection`); `selection` — начальный выбор (по умолчанию — все изменения).
    public func show(_ document: DiffDocument, selectionEnabled: Bool, selection: DiffSelection? = nil) {
        isLoading = false
        let keepPosition = self.document?.path == document.path
        let topRow = keepPosition ? topVisibleRow(in: layoutMode) : 0
        self.document = document
        syntax = .none
        isSelectionEnabled = selectionEnabled && document.supportsPartialSelection
        self.selection = selection ?? (isSelectionEnabled ? .all(in: document) : DiffSelection())
        armed = nil
        statusMessage = nil
        currentChange = nil
        clickedRow = nil
        pathLabel.stringValue = document.path.rawValue
        messageLabel.isHidden = !document.diff.isBinary
        messageLabel.stringValue = document.diff.isBinary ? String(localized: "Binary files differ", table: "UIGit", comment: "Diff placeholder for binary files") : ""
        applyDocument()
        if !keepPosition { alignColumnsToLeftPane() }
        scroll(toRow: min(topRow, max(document.rowCount(in: layoutMode) - 1, 0)), alignment: .top)
        refreshSourceAvailability()
        if let entry = pendingEntry {
            pendingEntry = nil
            if let block = DiffFileStepping.entryBlock(for: entry, blockCount: document.blocks.count) {
                move(to: block)
            }
        }
    }

    /// Файл, открытый переходом, не показал документа (ошибка, нет изменений): вход на
    /// изменение отменяется, иначе он достался бы следующему файлу.
    public func discardPendingEntry() {
        pendingEntry = nil
    }

    /// Соседние файлы списка могли измениться (список обновился, сменился порядок показа):
    /// кнопки пересчитываются, взвод к прежнему соседу и устаревшее сообщение о крае снимаются.
    /// Соседи читаются в обе стороны всегда: встраивание, вызвавшее это внутри
    /// `withObservationTracking`, так подписывается на их источник.
    public func refreshFileNavigation() {
        let neighbors: [DiffStepDirection: String?] = [
            .forward: fileNavigation?.neighborID(.forward), .backward: fileNavigation?.neighborID(.backward),
        ]
        if let armed {
            if neighbors[armed] != armedNeighbor {
                self.armed = nil
                statusMessage = nil
            }
        } else if let message = statusMessage,
            neighbors.contains(where: { $0.value != nil && message == DiffFileStepping.edgeMessage(for: $0.key) }) {
            statusMessage = nil
        }
        updateNavigationState()
    }

    /// Подсветка синтаксиса показанного документа (приходит позже документа, вне главного
    /// потока). Для другого документа не применяется.
    public func showSyntax(_ highlights: DiffSyntaxHighlights, for document: DiffDocument) {
        guard self.document == document, syntax != highlights else { return }
        syntax = highlights
        applyDocument()
    }

    /// Показать сообщение вместо диффа (загрузка, ошибка, нет изменений).
    public func showMessage(_ text: String, path: RepoPath? = nil, isLoading: Bool = false) {
        self.isLoading = isLoading
        document = nil
        syntax = .none
        isSelectionEnabled = false
        selection = DiffSelection()
        armed = nil
        statusMessage = nil
        currentChange = nil
        clickedRow = nil
        pathLabel.stringValue = path?.rawValue ?? ""
        messageLabel.stringValue = text
        messageLabel.isHidden = false
        applyDocument()
        refreshSourceAvailability()
    }

    // MARK: Навигация

    /// F7: следующее изменение; на последнем — подсказка, второе нажатие открывает следующий файл
    /// списка. Возвращает `false`, если дальше некуда (край последнего файла).
    @discardableResult
    public func goToNextChange() -> Bool { step(.forward) }

    /// ⇧F7: предыдущее изменение; на первом — подсказка, второе нажатие открывает предыдущий файл.
    @discardableResult
    public func goToPreviousChange() -> Bool { step(.backward) }

    /// Перейти к блоку изменений по номеру.
    @discardableResult
    public func go(toChange index: Int) -> Bool {
        guard let document, document.blocks.indices.contains(index) else { return false }
        move(to: index)
        return true
    }

    private func step(_ direction: DiffStepDirection) -> Bool {
        // Соседний файл ещё грузится: пропускать его нажатием нельзя.
        if isLoading { return true }
        pendingEntry = nil
        // Сосед сменился после взвода, а сигнал ещё не дошёл: не открывать файл, которого не было в подсказке.
        if let armed, fileNavigation?.neighborID(armed) != armedNeighbor { self.armed = nil }
        let outcome = DiffFileStepping.step(
            direction, current: currentChange,
            row: topVisibleRow(in: layoutMode) + (direction == .backward ? 1 : 0), in: document, layout: layoutMode,
            hasNeighbor: fileNavigation?.neighborName(direction) != nil, armed: armed)
        switch outcome {
        case .moveToBlock(let block):
            move(to: block)
            return true
        case .arm(let direction):
            armed = direction
            armedNeighbor = fileNavigation?.neighborID(direction)
            statusMessage = fileNavigation?.neighborName(direction).map {
                DiffFileStepping.hint(for: direction, neighborName: $0)
            }
            updateNavigationState()
            return true
        case .openNeighbor(let direction):
            armed = nil
            statusMessage = nil
            clickedRow = nil
            pendingEntry = direction
            updateNavigationState()
            fileNavigation?.open(direction)
            return true
        case .atEdge(let direction):
            NSSound.beep()
            armed = nil
            statusMessage = fileNavigation == nil ? nil : DiffFileStepping.edgeMessage(for: direction)
            updateNavigationState()
            return false
        }
    }

    private func move(to block: Int) {
        guard let document else { return }
        armed = nil
        statusMessage = nil
        currentChange = block
        clickedRow = nil
        updateNavigationState()
        let rows = document.rows(of: block, in: layoutMode)
        highlight(rows)
        scroll(toRow: rows.lowerBound, alignment: .third)
    }

    /// F4 / кнопка: открыть файл рабочего дерева на строке новой стороны, соответствующей месту
    /// в диффе. Недоступно — сигнал (кнопка в этом случае выключена).
    @objc public func jumpToSource(_ sender: Any?) {
        guard canJumpToSource, let document, let sourceJump else {
            NSSound.beep()
            return
        }
        let row = DiffSourceJump.anchorRow(
            clickedRow: clickedRow, currentChange: currentChange, topVisibleRow: topVisibleRow(in: layoutMode),
            in: document, layout: layoutMode)
        sourceJump.open(document.path, DiffSourceJump.line(forRow: row, in: document, layout: layoutMode))
    }

    /// Доступность перехода: есть показанный текстовый дифф, встраивание умеет открывать файл,
    /// файл есть на диске (проверяется асинхронно при показе документа).
    private func refreshSourceAvailability() {
        availabilityGeneration += 1
        let generation = availabilityGeneration
        guard let document, !document.diff.isBinary, let sourceJump else {
            canJumpToSource = false
            return
        }
        let path = document.path
        canJumpToSource = false
        Task { [weak self] in
            let exists = await sourceJump.exists(path)
            guard let self, self.availabilityGeneration == generation else { return }
            self.canJumpToSource = exists
        }
    }

    @objc public func selectNextChange(_ sender: Any?) { goToNextChange() }
    @objc public func selectPreviousChange(_ sender: Any?) { goToPreviousChange() }

    public func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        menuItem.action == #selector(jumpToSource(_:)) ? canJumpToSource : true
    }

    public override func keyDown(with event: NSEvent) {
        let key = event.charactersIgnoringModifiers?.unicodeScalars.first.map { Int($0.value) }
        if key == NSF7FunctionKey {
            if event.modifierFlags.contains(.shift) { goToPreviousChange() } else { goToNextChange() }
            return
        }
        super.keyDown(with: event)
    }

    // MARK: Устройство

    private func setUp() {

        pathLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .medium)
        pathLabel.textColor = .theme(.textPrimary)
        pathLabel.lineBreakMode = .byTruncatingMiddle
        counterLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        counterLabel.textColor = .theme(.textSecondary)
        layoutSegments.controlSize = .small
        layoutSegments.selectedSegment = 0
        layoutSegments.target = self
        layoutSegments.action = #selector(layoutSegmentChanged(_:))
        configure(previousButton, symbol: "arrow.up", title: String(localized: "Previous Difference", table: "UIGit", comment: "Diff toolbar button"), shortcut: "⇧F7",
                  action: #selector(selectPreviousChange(_:)))
        configure(nextButton, symbol: "arrow.down", title: String(localized: "Next Difference", table: "UIGit", comment: "Diff toolbar button"), shortcut: "F7",
                  action: #selector(selectNextChange(_:)))
        configure(jumpButton, symbol: "pencil", title: String(localized: "Jump to Source", table: "UIGit", comment: "Diff toolbar button"), shortcut: "F4",
                  action: #selector(jumpToSource(_:)))
        jumpButton.isEnabled = false
        for view in [pathLabel, counterLabel, layoutSegments, previousButton, nextButton, jumpButton] as [NSView] {
            header.addSubview(view)
        }
        addSubview(header)

        for (scroll, pane) in [(leftScroll, leftPane), (rightScroll, rightPane)] {
            scroll.hasVerticalScroller = true
            scroll.hasHorizontalScroller = true
            scroll.autohidesScrollers = true
            scroll.scrollerStyle = .overlay
            scroll.drawsBackground = true
            scroll.backgroundColor = .theme(.editorBackground)
            scroll.documentView = pane
            scroll.contentView.postsBoundsChangedNotifications = true
            pane.onMouseDown = { [weak self] row in
                self?.clickedRow = row
                self?.resetStepping()
                self?.takeFocus()
            }
            addSubview(scroll)
            let observer = NotificationCenter.default.addObserver(
                forName: NSView.boundsDidChangeNotification, object: scroll.contentView, queue: .main
            ) { [weak self, weak scroll] _ in
                MainActor.assumeIsolated {
                    guard let self, let scroll else { return }
                    self.scrolled(scroll)
                }
            }
            observers.append(observer)
        }
        gutter.onToggle = { [weak self] block in self?.toggle(block: block) }
        gutter.onMouseDown = { [weak self] in self?.takeFocus() }
        addSubview(gutter)

        messageLabel.font = .systemFont(ofSize: NSFont.systemFontSize)
        messageLabel.textColor = .theme(.textSecondary)
        messageLabel.alignment = .center
        messageLabel.isHidden = true
        addSubview(messageLabel)

        updateNavigationState()
        applyDocument()
    }

    /// Кнопка без текста: подсказка «Название (сочетание)» и название для VoiceOver.
    /// F7 / ⇧F7 обрабатывает вьюер (`keyDown`), в keymap команд их нет.
    private func configure(_ button: HoverIconButton, symbol: String, title: String, shortcut: String, action: Selector) {
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
        button.contentTintColor = .theme(.textSecondary)
        button.toolTip = "\(title) (\(shortcut))"
        button.setAccessibilityLabel(title)
        button.target = self
        button.action = action
    }

    private func takeFocus() {
        window?.makeFirstResponder(self)
    }

    @objc private func layoutSegmentChanged(_ sender: NSSegmentedControl) {
        layoutMode = sender.selectedSegment == 1 ? .unified : .sideBySide
    }

    private func toggle(block: Int) {
        guard let document, isSelectionEnabled else { return }
        selection.toggle(block: block, in: document)
        onSelectionChange?(selection)
    }

    /// Строки документа — в панели, по текущему виду.
    private func applyDocument() {
        if let document, !document.diff.isBinary {
            switch layoutMode {
            case .sideBySide:
                let lines = DiffPaneLine.sideBySide(document, syntax: syntax)
                leftPane.lines = lines.left
                rightPane.lines = lines.right
            case .unified:
                leftPane.lines = DiffPaneLine.unified(document, syntax: syntax)
                rightPane.lines = []
            }
        } else {
            leftPane.lines = []
            rightPane.lines = []
        }
        leftPane.highlightedRows = nil
        rightPane.highlightedRows = nil
        if let currentChange, let document {
            highlight(document.rows(of: currentChange, in: layoutMode))
        }
        updateGutter()
        updateNavigationState()
        needsLayout = true
        layoutSubtreeIfNeeded()
    }

    private func highlight(_ rows: Range<Int>) {
        leftPane.highlightedRows = rows
        rightPane.highlightedRows = layoutMode == .sideBySide ? rows : nil
    }

    private func updateGutter() {
        guard let document else {
            gutter.blocks = []
            gutter.showsCheckboxes = false
            return
        }
        gutter.showsCheckboxes = isSelectionEnabled
        gutter.blocks = document.blocks.indices.map { index in
            DiffGutterView.Block(
                rows: document.rows(of: index, in: layoutMode), kind: document.blocks[index].kind,
                state: selection.state(of: index, in: document))
        }
    }

    /// Любое другое действие снимает взвод и сообщение (таймера нет).
    private func resetStepping() {
        pendingEntry = nil
        guard armed != nil || statusMessage != nil else { return }
        armed = nil
        statusMessage = nil
        updateNavigationState()
    }

    private func updateNavigationState() {
        let count = document?.blocks.count ?? 0
        if let statusMessage {
            counterLabel.stringValue = statusMessage
        } else if document == nil {
            counterLabel.stringValue = ""
        } else if count == 0 {
            counterLabel.stringValue = String(localized: "No differences", table: "UIGit", comment: "Diff counter")
        } else if let currentChange {
            counterLabel.stringValue = String(localized: "\(currentChange + 1) of \(count) differences", table: "UIGit", comment: "Diff counter: index of current difference, total")
        } else {
            counterLabel.stringValue = count == 1 ? String(localized: "1 difference", table: "UIGit", comment: "Diff counter, exactly one") : String(localized: "\(count) differences", table: "UIGit", comment: "Diff counter")
        }
        previousButton.isEnabled = count > 0 || fileNavigation?.neighborName(.backward) != nil
        nextButton.isEnabled = count > 0 || fileNavigation?.neighborName(.forward) != nil
        // Ширина счётчика меняется — заголовок раскладывается заново.
        needsLayout = true
    }

    // MARK: Раскладка и прокрутка

    public override func layout() {
        super.layout()
        // Изменение размеров само сдвигает clip view; это не прокрутка, другой панели не передаётся.
        let wasSyncing = isSyncingScroll
        isSyncingScroll = true
        defer { isSyncingScroll = wasSyncing }
        let width = bounds.width
        let headerHeight = Self.headerHeight
        header.frame = NSRect(x: 0, y: 0, width: width, height: headerHeight)
        layoutHeader()

        let content = NSRect(x: 0, y: headerHeight, width: width, height: max(bounds.height - headerHeight, 0))
        let hasText = document.map { !$0.diff.isBinary } ?? false
        let gutterWidth = DiffGutterView.width
        switch (layoutMode, hasText) {
        case (_, false):
            leftScroll.isHidden = true
            rightScroll.isHidden = true
            gutter.isHidden = true
        case (.sideBySide, true):
            let paneWidth = floor((content.width - gutterWidth) / 2)
            leftScroll.frame = NSRect(x: 0, y: content.minY, width: paneWidth, height: content.height)
            gutter.frame = NSRect(x: paneWidth, y: content.minY, width: gutterWidth, height: content.height)
            rightScroll.frame = NSRect(
                x: paneWidth + gutterWidth, y: content.minY, width: content.width - paneWidth - gutterWidth,
                height: content.height)
            leftScroll.isHidden = false
            rightScroll.isHidden = false
            gutter.isHidden = false
        case (.unified, true):
            gutter.frame = NSRect(x: 0, y: content.minY, width: gutterWidth, height: content.height)
            leftScroll.frame = NSRect(
                x: gutterWidth, y: content.minY, width: content.width - gutterWidth, height: content.height)
            leftScroll.isHidden = false
            rightScroll.isHidden = true
            gutter.isHidden = false
        }
        for (scroll, pane) in [(leftScroll, leftPane), (rightScroll, rightPane)] where !scroll.isHidden {
            let visible = scroll.contentSize
            pane.frame = NSRect(
                x: 0, y: 0, width: max(pane.contentWidth, visible.width), height: max(pane.contentHeight, visible.height))
        }
        let labelHeight: CGFloat = 20
        messageLabel.frame = NSRect(
            x: content.minX + 16, y: content.midY - labelHeight / 2, width: max(content.width - 32, 0),
            height: labelHeight)
        gutter.scrollOffset = leftScroll.contentView.bounds.origin.y
        for scroll in [leftScroll, rightScroll] {
            columnOffsets[scroll] = columnOffset(scroll.contentView.bounds.origin.x, in: scroll)
        }
    }

    private func layoutHeader() {
        let height = Self.headerHeight
        let margin: CGFloat = 8
        let buttonSize: CGFloat = 22
        var x = bounds.width - margin
        layoutSegments.sizeToFit()
        x -= layoutSegments.frame.width
        layoutSegments.frame.origin = NSPoint(x: x, y: (height - layoutSegments.frame.height) / 2)
        x -= margin + buttonSize
        jumpButton.frame = NSRect(x: x, y: (height - buttonSize) / 2, width: buttonSize, height: buttonSize)
        x -= margin + buttonSize
        nextButton.frame = NSRect(x: x, y: (height - buttonSize) / 2, width: buttonSize, height: buttonSize)
        x -= buttonSize
        previousButton.frame = NSRect(x: x, y: (height - buttonSize) / 2, width: buttonSize, height: buttonSize)
        counterLabel.sizeToFit()
        x -= margin + counterLabel.frame.width
        counterLabel.frame.origin = NSPoint(x: x, y: (height - counterLabel.frame.height) / 2)
        pathLabel.sizeToFit()
        let pathWidth = max(min(pathLabel.frame.width, x - 2 * margin), 0)
        pathLabel.frame = NSRect(
            x: margin, y: (height - pathLabel.frame.height) / 2, width: pathWidth, height: pathLabel.frame.height)
    }

    /// Прокрутка одной панели повторяется в жёлобе и другой панели. Вертикаль — как есть.
    /// Горизонталь — только когда источник сдвинулся по ней в пределах своего содержимого
    /// (не при вертикальной прокрутке и не при отдаче за край), и в пределах содержимого
    /// получателя: прокрутка над узкой панелью не сбрасывает смещение широкой.
    private func scrolled(_ source: NSScrollView) {
        guard !isSyncingScroll else { return }
        isSyncingScroll = true
        defer { isSyncingScroll = false }
        let origin = source.contentView.bounds.origin
        let column = columnOffset(origin.x, in: source)
        let movedSideways = columnOffsets[source] != column
        columnOffsets[source] = column
        let other = source === leftScroll ? rightScroll : leftScroll
        if !other.isHidden {
            var target = NSPoint(x: other.contentView.bounds.origin.x, y: origin.y)
            if movedSideways {
                target.x = columnOffset(column, in: other)
                columnOffsets[other] = target.x
            }
            if other.contentView.bounds.origin != target {
                other.contentView.scroll(to: target)
                other.reflectScrolledClipView(other.contentView)
            }
        }
        gutter.scrollOffset = origin.y
    }

    /// `x`, ограниченный горизонтальным диапазоном прокрутки панели.
    private func columnOffset(_ x: CGFloat, in scroll: NSScrollView) -> CGFloat {
        let width = scroll.documentView?.frame.width ?? 0
        return min(max(x, 0), max(width - scroll.contentView.bounds.width, 0))
    }

    /// Новое содержимое (другой файл или вид): следующая прокрутка левой панели ставит правую
    /// на те же колонки.
    private func alignColumnsToLeftPane() {
        columnOffsets[leftScroll] = nil
    }

    private enum ScrollAlignment {
        case top
        /// Строка на трети высоты: видно и изменение, и контекст над ним.
        case third
    }

    private func scroll(toRow row: Int, alignment: ScrollAlignment) {
        let clip = leftScroll.contentView
        let visibleHeight = clip.bounds.height
        var y = CGFloat(row) * metrics.rowHeight
        if alignment == .third { y -= visibleHeight / 3 }
        let maxY = max(leftPane.frame.height - visibleHeight, 0)
        y = min(max(y, 0), maxY)
        clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: y))
        leftScroll.reflectScrolledClipView(clip)
        scrolled(leftScroll)
    }

    private func topVisibleRow(in layout: DiffLayout) -> Int {
        DiffRowRange.visibleRows(
            minY: leftScroll.contentView.bounds.origin.y, maxY: leftScroll.contentView.bounds.origin.y,
            rowHeight: metrics.rowHeight, count: Int.max)?.lowerBound ?? 0
    }

    /// Та же строка файла в другом виде: по номеру новой (или старой) строки. Строка без
    /// номеров (пропуск) берёт ближайшую строку с номером выше.
    private func equivalentRow(_ row: Int, from: DiffLayout, to: DiffLayout) -> Int {
        guard let document, from != to else { return row }
        var old: Int?
        var new: Int?
        switch from {
        case .sideBySide:
            for index in stride(from: min(row, document.sideBySide.count - 1), through: 0, by: -1) {
                let source = document.sideBySide[index]
                if source.left != nil || source.right != nil {
                    old = source.left?.number
                    new = source.right?.number
                    break
                }
            }
        case .unified:
            for index in stride(from: min(row, document.unified.count - 1), through: 0, by: -1) {
                let source = document.unified[index]
                if source.oldNumber != nil || source.newNumber != nil {
                    old = source.oldNumber
                    new = source.newNumber
                    break
                }
            }
        }
        guard old != nil || new != nil else { return 0 }
        switch to {
        case .sideBySide:
            return document.sideBySide.firstIndex {
                (new != nil && $0.right?.number == new) || (new == nil && $0.left?.number == old)
            } ?? 0
        case .unified:
            return document.unified.firstIndex {
                (new != nil && $0.newNumber == new) || (new == nil && $0.oldNumber == old)
            } ?? 0
        }
    }
}

/// Полоса заголовка вьюера: фон панели и нижний разделитель.
@MainActor
private final class HeaderView: NSView {
    private let colors = DiffColors()

    override var isFlipped: Bool { true }

    override func draw(_ rect: NSRect) {
        // Рисуем только внутри своих границ: при снимке dirtyRect может их превышать.
        let dirtyRect = rect.intersection(bounds)
        colors.panelBackground.setFill()
        dirtyRect.fill()
        colors.separator.setFill()
        NSRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1).fill()
    }
}
