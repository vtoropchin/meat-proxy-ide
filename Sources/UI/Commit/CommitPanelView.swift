import AppKit
import Core
import Observation

/// Панель коммита (слева): дерево изменений с флажками файлов, сообщение с историей,
/// amend, Commit / Commit and Push, Rollback выбранного. Флажки строк — в окне диффа
/// (двойной щелчок или Enter по файлу). Логика — `CommitWorkflow` (Core), вью только
/// показывает её состояние и передаёт действия.
@MainActor
public final class CommitPanelView: NSView, NSTextViewDelegate, NSMenuItemValidation {
    public let workflow: CommitWorkflow

    private let outline: ChangeTreeOutline
    private let toolbar = NSStackView()
    private let messageView = CommitMessageTextView()
    private let messageScroll = NSScrollView()
    private let amendCheckbox = NSButton(checkboxWithTitle: "Amend", target: nil, action: nil)
    private let historyButton = HoverIconButton(
        symbol: "clock.arrow.circlepath", title: "Commit Message History")
    private let commitButton = NSButton(title: "Commit", target: nil, action: nil)
    private let commitAndPushButton = NSButton(title: "Commit and Push…", target: nil, action: nil)
    private let progress = NSProgressIndicator()
    private let statusLabel = NSTextField(wrappingLabelWithString: "")
    private let summaryLabel = NSTextField(labelWithString: "")
    /// Пустое состояние дерева: изменённых файлов нет.
    let emptyLabel = NSTextField(labelWithString: "No changes")
    /// Окно диффа создаётся при первом показе.
    private(set) var diffWindowController: CommitDiffWindowController?
    private let sourceJump: DiffSourceJumpAction?
    private var observedTree: [ChangeTreeNode] = []
    private var observedInclusion = CommitInclusion()
    private var observedRevision = -1

    public init(workflow: CommitWorkflow, sourceJump: DiffSourceJumpAction? = nil) {
        self.workflow = workflow
        self.sourceJump = sourceJump
        outline = ChangeTreeOutline(workflow: workflow)
        super.init(frame: NSRect(x: 0, y: 0, width: 320, height: 600))
        setUp()
        workflow.sync()
        render()
        observe()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    // MARK: Команды (меню, keymap)

    /// ⌘K: фокус в поле сообщения.
    public func focusMessage() {
        window?.makeFirstResponder(messageView)
    }

    /// Сохранить несохранённые правки редактора и перечитать изменения (⌘K): файл, изменённый
    /// только в буфере, появляется в дереве.
    public func saveAndRefresh() {
        Task { await workflow.saveAndRefresh() }
    }

    /// Commit (⌘↩) или Commit and Push (⌥⌘K). Не готово к коммиту — фокус в сообщение.
    public func performCommit(push: Bool) {
        guard workflow.canCommit else {
            focusMessage()
            saveAndRefresh()
            return
        }
        Task { await workflow.commit(push: push) }
    }

    // MARK: Наблюдение за моделью

    private func observe() {
        withObservationTracking {
            _ = workflow.repository.revision
            _ = workflow.tree
            _ = workflow.inclusion
            _ = workflow.message
            _ = workflow.amend
            _ = workflow.isBusy
            _ = workflow.outcome
            _ = workflow.history
            _ = workflow.repository.status
            _ = workflow.repository.operation
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.render()
                self.observe()
            }
        }
    }

    private func render() {
        workflow.sync()
        if workflow.tree != observedTree {
            observedTree = workflow.tree
            outline.reload()
        } else if workflow.inclusion != observedInclusion {
            outline.refreshCheckboxes()
        }
        observedInclusion = workflow.inclusion
        // До первого чтения статуса «нет изменений» не утверждаем.
        emptyLabel.isHidden = workflow.repository.status == nil || !workflow.tree.isEmpty
        if workflow.repository.revision != observedRevision {
            observedRevision = workflow.repository.revision
            diffWindowController?.repositoryChanged()
        }

        if messageView.string != workflow.message {
            messageView.string = workflow.message
        }
        amendCheckbox.state = workflow.amend ? .on : .off
        let busy = workflow.isBusy
        busy ? progress.startAnimation(nil) : progress.stopAnimation(nil)
        commitButton.isEnabled = workflow.canCommit
        commitAndPushButton.isEnabled = workflow.canCommit
        amendCheckbox.isEnabled = !busy
        historyButton.isEnabled = !workflow.history.messages.isEmpty
        summaryLabel.stringValue = Self.summary(
            workflow.includedCount, amend: workflow.amend, operation: workflow.repository.operation)
        renderOutcome()
        if let reason = workflow.blockedReason, workflow.outcome == nil {
            statusLabel.stringValue = reason
            statusLabel.textColor = .theme(.statusWarning)
            statusLabel.isHidden = false
        }
    }

    private func renderOutcome() {
        let (text, token): (String, ThemeToken) = switch workflow.outcome {
        case nil: ("", .textSecondary)
        case .committed(let id)?: ("Committed \(id.short())", .statusSuccess)
        case .committedAndPushed(let id)?: ("Committed and pushed \(id.short())", .statusSuccess)
        case .pushFailed(let id, let message)?: ("Committed \(id.short()), push failed: \(message)", .statusError)
        case .rolledBack(let count)?: (count == 1 ? "Rolled back 1 file" : "Rolled back \(count) files", .statusInfo)
        case .failed(let message)?: (message, .statusError)
        }
        statusLabel.stringValue = text
        statusLabel.textColor = .theme(token)
        statusLabel.isHidden = text.isEmpty
    }

    private static func summary(_ count: Int, amend: Bool, operation: InProgressOperation) -> String {
        let files = count == 1 ? "1 file" : "\(count) files"
        switch operation {
        // Коммит идёт через индекс: результат операции войдёт и без флажков.
        case .merge: return "\(files) + merge result"
        case .cherryPick: return "\(files) + cherry-pick result"
        case .revert: return "\(files) + revert result"
        case .none, .rebase: break
        }
        return amend ? "\(files) selected, amending last commit" : "\(files) selected"
    }

    // MARK: Действия

    @objc private func commitClicked(_ sender: Any?) { performCommit(push: false) }

    @objc private func commitAndPushClicked(_ sender: Any?) { performCommit(push: true) }

    @objc private func amendClicked(_ sender: NSButton) {
        let on = sender.state == .on
        Task { await workflow.setAmend(on) }
    }

    @objc private func showHistory(_ sender: NSButton) {
        let menu = NSMenu(title: "Commit Message History")
        for message in workflow.history.messages {
            let firstLine = message.split(separator: "\n", omittingEmptySubsequences: false).first.map(String.init) ?? message
            let item = NSMenuItem(title: String(firstLine.prefix(80)), action: #selector(useHistoryMessage(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = message
            item.toolTip = message
            menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 4), in: sender)
    }

    @objc private func useHistoryMessage(_ sender: NSMenuItem) {
        guard let message = sender.representedObject as? String else { return }
        workflow.useHistoryMessage(message)
        focusMessage()
    }

    @objc func refreshChanges(_ sender: Any?) {
        let repository = workflow.repository
        Task { await repository.refresh() }
    }

    @objc func rollbackSelected(_ sender: Any?) {
        let paths = workflow.rollbackCandidates(outline.selectedFiles)
        guard !paths.isEmpty, let window else { return }
        Task { [weak self] in
            guard await RollbackConfirmation.ask(paths, in: window), let self else { return }
            await self.workflow.rollback(paths)
        }
    }

    @objc func showDiff(_ sender: Any?) {
        guard let entry = outline.selectedEntry else { return }
        let controller = diffWindowController ?? CommitDiffWindowController(
            workflow: workflow, sourceJump: sourceJump, fileNavigation: fileNavigation)
        diffWindowController = controller
        controller.show(entry)
    }

    /// F7 / ⇧F7 на краю диффа: соседний файл дерева изменений (видимые строки сверху вниз);
    /// открытие выделяет его в дереве, окно диффа показывает его по смене выделения.
    private var fileNavigation: DiffFileNavigation {
        DiffFileNavigation(
            neighborName: { [weak self] direction in
                guard let self, let path = self.diffWindowController?.shownPath else { return nil }
                return self.outline.neighbor(of: path, direction: direction)?.path.fileName
            },
            open: { [weak self] direction in
                guard let self, let path = self.diffWindowController?.shownPath,
                    let next = self.outline.neighbor(of: path, direction: direction)
                else { return }
                self.outline.select(next)
            })
    }

    @objc private func expandAll(_ sender: Any?) { outline.expandAll() }

    @objc private func collapseAll(_ sender: Any?) { outline.collapseAll() }

    @objc private func includeSelected(_ sender: Any?) { workflow.setIncluded(outline.selectedFiles, true) }

    @objc private func excludeSelected(_ sender: Any?) { workflow.setIncluded(outline.selectedFiles, false) }

    public func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(rollbackSelected(_:)), #selector(includeSelected(_:)), #selector(excludeSelected(_:)):
            !workflow.isBusy && !outline.selectedFiles.isEmpty
        case #selector(showDiff(_:)):
            outline.selectedEntry != nil
        default:
            true
        }
    }

    // MARK: NSTextViewDelegate

    public func textDidChange(_ notification: Notification) {
        workflow.message = messageView.string
    }

    // MARK: Вёрстка

    private func setUp() {
        toolbar.orientation = .horizontal
        toolbar.spacing = 2
        toolbar.edgeInsets = NSEdgeInsets(top: 2, left: 6, bottom: 2, right: 6)
        for (symbol, help, action) in [
            ("arrow.clockwise", "Refresh", #selector(refreshChanges(_:))),
            ("arrow.uturn.backward", ButtonTooltip.text("Rollback…", command: .rollback), #selector(rollbackSelected(_:))),
            ("plusminus", ButtonTooltip.text("Show Diff", command: .showDiff), #selector(showDiff(_:))),
            ("chevron.down.2", "Expand All", #selector(expandAll(_:))),
            ("chevron.up.2", "Collapse All", #selector(collapseAll(_:))),
        ] as [(String, String, Selector)] {
            toolbar.addArrangedSubview(Self.iconButton(symbol, help: help, target: self, action: action))
        }

        let treeScroll = NSScrollView()
        treeScroll.documentView = outline.outlineView
        treeScroll.hasVerticalScroller = true
        treeScroll.autohidesScrollers = true
        treeScroll.drawsBackground = true
        treeScroll.backgroundColor = .theme(.panelBackground)
        outline.onOpen = { [weak self] in self?.showDiff(nil) }
        outline.onSelectionChange = { [weak self] in
            guard let self, let diffWindow = self.diffWindowController, diffWindow.isVisible,
                let entry = self.outline.selectedEntry, entry.path != diffWindow.shownPath
            else { return }
            diffWindow.display(entry)
        }
        outline.outlineView.menu = contextMenu()
        emptyLabel.font = .systemFont(ofSize: 12)
        emptyLabel.textColor = .theme(.textSecondary)
        emptyLabel.alignment = .center
        emptyLabel.isHidden = true

        messageView.delegate = self
        messageView.disableFocusRing()
        messageScroll.disableFocusRing()
        messageView.isRichText = false
        messageView.allowsUndo = true
        messageView.font = .systemFont(ofSize: 13)
        messageView.textColor = .theme(.textPrimary)
        messageView.backgroundColor = .theme(.editorBackground)
        messageView.insertionPointColor = .theme(.editorCaret)
        messageView.isAutomaticQuoteSubstitutionEnabled = false
        messageView.isAutomaticDashSubstitutionEnabled = false
        messageView.isAutomaticTextReplacementEnabled = false
        messageView.textContainerInset = NSSize(width: 4, height: 6)
        messageView.isVerticallyResizable = true
        messageView.autoresizingMask = [.width]
        messageView.textContainer?.widthTracksTextView = true
        messageView.setAccessibilityLabel("Commit message")
        messageView.onCommit = { [weak self] in self?.performCommit(push: false) }
        messageScroll.documentView = messageView
        messageScroll.hasVerticalScroller = true
        messageScroll.autohidesScrollers = true
        messageScroll.borderType = .noBorder
        messageScroll.wantsLayer = true
        messageScroll.layer?.borderWidth = 1
        messageScroll.layer?.cornerRadius = 4
        applyLayerColors()
        messageView.placeholderString = "Commit Message"
        messageView.placeholderColor = .theme(.textDisabled)

        amendCheckbox.target = self
        amendCheckbox.action = #selector(amendClicked(_:))
        amendCheckbox.toolTip = "Amend the last commit"
        historyButton.target = self
        historyButton.action = #selector(showHistory(_:))
        summaryLabel.font = .systemFont(ofSize: 11)
        summaryLabel.textColor = .theme(.textSecondary)
        let optionsRow = NSStackView(views: [amendCheckbox, NSView(), summaryLabel, historyButton])
        optionsRow.orientation = .horizontal
        optionsRow.spacing = 6

        commitButton.target = self
        commitButton.action = #selector(commitClicked(_:))
        commitButton.keyEquivalent = "\r"
        commitButton.keyEquivalentModifierMask = .command
        commitButton.toolTip = "Commit (⌘↩)"
        commitAndPushButton.target = self
        commitAndPushButton.action = #selector(commitAndPushClicked(_:))
        commitAndPushButton.toolTip = "Commit and Push (⌥⌘K)"
        progress.style = .spinning
        progress.controlSize = .small
        progress.isDisplayedWhenStopped = false
        let buttonsRow = NSStackView(views: [commitButton, commitAndPushButton, progress, NSView()])
        buttonsRow.orientation = .horizontal
        buttonsRow.spacing = 8
        statusLabel.font = .systemFont(ofSize: 11)
        statusLabel.maximumNumberOfLines = 3
        statusLabel.isSelectable = true

        let bottom = NSStackView(views: [optionsRow, messageScroll, buttonsRow, statusLabel])
        bottom.orientation = .vertical
        bottom.alignment = .leading
        bottom.spacing = 6
        bottom.edgeInsets = NSEdgeInsets(top: 6, left: 8, bottom: 8, right: 8)
        for view in [optionsRow, messageScroll, buttonsRow, statusLabel] {
            view.widthAnchor.constraint(equalTo: bottom.widthAnchor, constant: -16).isActive = true
        }

        let separator = NSBox()
        separator.boxType = .separator
        for view in [toolbar, treeScroll, separator, bottom, emptyLabel] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            toolbar.topAnchor.constraint(equalTo: topAnchor),
            toolbar.leadingAnchor.constraint(equalTo: leadingAnchor),
            toolbar.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor),
            toolbar.heightAnchor.constraint(equalToConstant: 28),
            treeScroll.topAnchor.constraint(equalTo: toolbar.bottomAnchor),
            treeScroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            treeScroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            treeScroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 80),
            separator.topAnchor.constraint(equalTo: treeScroll.bottomAnchor),
            // Без явной высоты NSBox-разделитель растягивается и сжимает дерево до минимума.
            separator.heightAnchor.constraint(equalToConstant: 1),
            separator.leadingAnchor.constraint(equalTo: leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: trailingAnchor),
            bottom.topAnchor.constraint(equalTo: separator.bottomAnchor),
            bottom.leadingAnchor.constraint(equalTo: leadingAnchor),
            bottom.trailingAnchor.constraint(equalTo: trailingAnchor),
            bottom.bottomAnchor.constraint(equalTo: bottomAnchor),
            emptyLabel.centerXAnchor.constraint(equalTo: treeScroll.centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: treeScroll.centerYAnchor),
            emptyLabel.widthAnchor.constraint(lessThanOrEqualTo: treeScroll.widthAnchor, constant: -16),
            messageScroll.heightAnchor.constraint(equalToConstant: 110),
        ])
    }

    private func contextMenu() -> NSMenu {
        let menu = NSMenu(title: "Changes")
        for (title, action, key) in [
            ("Show Diff", #selector(showDiff(_:)), "d"),
            ("Include in Commit", #selector(includeSelected(_:)), ""),
            ("Exclude from Commit", #selector(excludeSelected(_:)), ""),
            ("Rollback…", #selector(rollbackSelected(_:)), ""),
            ("Refresh", #selector(refreshChanges(_:)), ""),
        ] as [(String, Selector, String)] {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.target = self
            menu.addItem(item)
        }
        return menu
    }

    /// Панель уходит из окна (окно проекта закрыто) — окно диффа закрывается вместе с ней.
    public override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil { diffWindowController?.close() }
    }

    public override func draw(_ dirtyRect: NSRect) {
        NSColor.theme(.panelBackground).setFill()
        dirtyRect.fill()
    }

    /// Цвета слоёв не динамические: переприменяются при смене темы.
    public override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyLayerColors()
    }

    private func applyLayerColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            messageScroll.layer?.borderColor = NSColor.theme(.separator).cgColor
        }
    }

    public override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        // ⌘D — дифф выделенного файла, пока фокус в дереве.
        if modifiers == .command, event.charactersIgnoringModifiers == "d",
            window?.firstResponder === outline.outlineView
        {
            showDiff(nil)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    private static func iconButton(_ symbol: String, help: String, target: AnyObject, action: Selector) -> HoverIconButton {
        let button = HoverIconButton(symbol: symbol, title: help)
        button.target = target
        button.action = action
        button.contentTintColor = .theme(.textSecondary)
        return button
    }
}

/// Поле сообщения: ⌘↩ — Commit (как в JetBrains), Tab переводит фокус, а не вставляет табуляцию.
@MainActor
final class CommitMessageTextView: NSTextView {
    var onCommit: (() -> Void)?

    /// Подсказка рисуется самим полем: начало и шрифт берутся из его метрик, поэтому она
    /// стоит ровно там, где появится вводимый текст.
    var placeholderString = "" { didSet { needsDisplay = true } }
    var placeholderColor: NSColor = .placeholderTextColor { didSet { needsDisplay = true } }

    /// Левый верхний угол первой строки (координаты вью): отступ контейнера + lineFragmentPadding.
    var placeholderOrigin: NSPoint {
        NSPoint(
            x: textContainerOrigin.x + (textContainer?.lineFragmentPadding ?? 0),
            y: textContainerOrigin.y
        )
    }

    /// Те же шрифт и стиль абзаца, что у вводимого текста.
    var placeholderAttributes: [NSAttributedString.Key: Any] {
        var attributes = typingAttributes
        attributes[.font] = font ?? .systemFont(ofSize: 13)
        attributes[.foregroundColor] = placeholderColor
        return attributes
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard string.isEmpty, !placeholderString.isEmpty, !hasMarkedText() else { return }
        NSAttributedString(string: placeholderString, attributes: placeholderAttributes)
            .draw(at: placeholderOrigin)
    }

    override func didChangeText() {
        super.didChangeText()
        needsDisplay = true
    }

    override func keyDown(with event: NSEvent) {
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if modifiers == .command, event.charactersIgnoringModifiers == "\r" {
            onCommit?()
            return
        }
        super.keyDown(with: event)
    }

    override func insertTab(_ sender: Any?) {
        window?.selectNextKeyView(sender)
    }

    override func insertBacktab(_ sender: Any?) {
        window?.selectPreviousKeyView(sender)
    }
}

// ⌘D и ⌥⌘Z главного меню (`Command.changeCommands`) приходят сюда по цепочке ответчиков.
extension CommitPanelView: ChangeActions {}
