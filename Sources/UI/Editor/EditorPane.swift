import AppKit
import Core
import SwiftUI

/// Содержимое одной вкладки: текст (NSTextView на TextKit 2 с полем номеров и отметок)
/// или заглушка для бинарных и слишком больших файлов. Буфер правки живёт здесь,
/// модели `EditorDocument` он доступен через `textSource`.
/// Содержимое вкладки файла в центральной области: сам редактор или обёртка вокруг него.
@MainActor
protocol EditorTabContent: NSView {
    var editor: EditorPane { get }
    func focus()
}

@MainActor
final class EditorPane: NSView, NSTextViewDelegate, EditorTabContent {
    /// Задержка пересчёта отметок и подсветки после правки.
    static let editDebounce: Duration = .milliseconds(250)

    let document: EditorDocument
    private weak var session: EditorSession?

    private let scrollView: NSScrollView
    var sourceScrollView: NSScrollView { scrollView }
    var editor: EditorPane { self }
    /// Текст буфера изменён: набором или перечитыванием с диска.
    var textDidChangeHandler: () -> Void = {}
    /// Сейчас будет переход к позиции: обёртка показывает скрытый исходник.
    var willRevealHandler: () -> Void = {}
    /// Верхний отступ текста изменился: показана или убрана строка поиска.
    var topInsetDidChange: () -> Void = {}
    /// Высота строки поиска/замены над текстом; 0 — её нет.
    var topInset: CGFloat { scrollView.contentView.contentInsets.top }
    let textView: NSTextView
    let gutter: EditorGutterView
    private(set) var placeholder: NSView?

    /// Свой стек отмены у каждой вкладки: иначе NSTextView берёт общий `window.undoManager`,
    /// и ⌘Z в одной вкладке отменяет правку в скрытой другой.
    private let undoStack = UndoManager()
    private var lineIndex = LineIndex()
    private var lineIndexIsStale = false
    private var installedVersion = -1
    private var pendingEdit: Task<Void, Never>?
    private var highlightTask: Task<Void, Never>?

    init(document: EditorDocument, session: EditorSession) {
        self.document = document
        self.session = session
        scrollView = NSTextView.scrollableTextView()
        // swiftlint:disable:next force_cast
        textView = EditorTextView.replacing(scrollView.documentView as! NSTextView)
        let clipView = EditorClipView()
        scrollView.contentView = clipView
        scrollView.documentView = textView
        gutter = EditorGutterView(scrollView: scrollView, textView: textView)
        super.init(frame: .zero)
        configureTextView()
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(scrollView)
        pin(scrollView)
        gutter.lineIndex = { [weak self] in self?.currentLineIndex() ?? LineIndex() }
        // Панель освобождена — nil: модель возьмёт снимок, а не пустую строку.
        document.textSource = { [weak self] in self?.textView.string }
        clipView.insetsDidChange = { [weak self] in
            self?.updateTextWidth()
            self?.topInsetDidChange()
        }
        track()
        installSymbolNavigation()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func layout() {
        super.layout()
        updateTextWidth()
    }

    /// Ширина текста: не уже видимой области и не уже самой длинной строки (перенос выключен).
    /// Видимая область — без отступов клип-вью (поле номеров), иначе короткий файл прокручивается вбок.
    func updateTextWidth() {
        guard let font = textView.font else { return }
        let columns = CGFloat(currentLineIndex().widestLineColumns + 2)
        let advance = ("0" as NSString).size(withAttributes: [.font: font]).width
        let padding = (textView.textContainer?.lineFragmentPadding ?? 0) * 2 + textView.textContainerInset.width * 2
        let insets = scrollView.contentView.contentInsets
        let visibleWidth = scrollView.contentSize.width - insets.left - insets.right
        let width = ceil(max(visibleWidth, columns * advance + padding))
        if abs(textView.frame.width - width) > 0.5 {
            textView.setFrameSize(NSSize(width: width, height: textView.frame.height))
        }
    }

    /// Фокус в текст при показе вкладки.
    func focus() {
        // Скрытый исходник (Markdown «Preview») фокус не берёт: набор шёл бы вслепую.
        guard placeholder == nil, !isHiddenOrHasHiddenAncestor else { return }
        window?.makeFirstResponder(textView)
    }

    // MARK: - Настройка

    private func configureTextView() {
        textView.delegate = self
        textView.isRichText = false
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.usesFindBar = true
        textView.isIncrementalSearchingEnabled = true
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isContinuousSpellCheckingEnabled = false
        textView.isGrammarCheckingEnabled = false
        textView.smartInsertDeleteEnabled = false
        textView.isAutomaticLinkDetectionEnabled = false
        textView.isAutomaticDataDetectionEnabled = false
        textView.usesFontPanel = false
        // Файл, брошенный на текст, открывается во вкладке (EditorAreaView), а не вставляет путь.
        textView.unregisterDraggedTypes()
        textView.registerForDraggedTypes([.string])

        let font = NSFont.editor()
        textView.font = font
        textView.textColor = .theme(.syntaxPlain)
        textView.typingAttributes = [.font: font, .foregroundColor: NSColor.theme(.syntaxPlain)]
        textView.backgroundColor = .theme(.editorBackground)
        textView.drawsBackground = true
        textView.insertionPointColor = .theme(.editorCaret)
        textView.selectedTextAttributes = [.backgroundColor: NSColor.theme(.editorSelection)]
        textView.textContainerInset = NSSize(width: 4, height: 4)

        // Без переноса строк, как в IDE: горизонтальная прокрутка. Ширину текста задаёт
        // `updateTextWidth()` по самой длинной строке, контейнер следует за ней. Контейнер
        // фиксированной огромной ширины (или isHorizontallyResizable) заставляет TextKit 2
        // разметить весь файл сразу: ~10 МБ на 1000 подсвеченных строк, а не только видимое.
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = []
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.textContainer?.widthTracksTextView = true

        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = true
        scrollView.backgroundColor = .theme(.editorBackground)
        scrollView.verticalRulerView = gutter
        scrollView.hasVerticalRuler = true
        scrollView.rulersVisible = true
    }

    private func pin(_ view: NSView) {
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: leadingAnchor),
            view.trailingAnchor.constraint(equalTo: trailingAnchor),
            view.topAnchor.constraint(equalTo: topAnchor),
            view.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    // MARK: - Модель → вью

    /// Следит за документом: замена снимка, отметки, запрос перехода.
    private func track() {
        withObservationTracking {
            apply(contentVersion: document.contentVersion)
            gutter.setMarkers(document.changeMarkers)
            if let request = document.revealRequest { perform(request) }
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.track() }
        }
    }

    private func apply(contentVersion: Int) {
        guard contentVersion != installedVersion else { return }
        installedVersion = contentVersion
        switch document.content {
        case .text(let text, _, let readOnly):
            removePlaceholder()
            (textView as? EditorTextView)?.clearCommandHover()
            textView.string = text
            textView.isEditable = !readOnly
            // Действия отмены относятся к прежнему тексту.
            undoStack.removeAllActions()
            textView.setSelectedRange(NSRange(location: 0, length: 0))
            invalidateLines()
            scheduleHighlight()
        case .unsupported(let reason):
            textView.string = ""
            showPlaceholder(for: reason)
        }
        textDidChangeHandler()
    }

    private func showPlaceholder(for reason: UnsupportedReason) {
        removePlaceholder()
        let view = NSHostingView(rootView: UnsupportedFileView(fileName: document.title, reason: reason))
        view.translatesAutoresizingMaskIntoConstraints = false
        addSubview(view)
        pin(view)
        // Скрытый текст не должен оставаться в фокусе: ⌘F/⌘L ушли бы ему.
        if let window, let responder = window.firstResponder as? NSView, responder.isDescendant(of: scrollView) {
            window.makeFirstResponder(nil)
        }
        scrollView.isHidden = true
        placeholder = view
    }

    private func removePlaceholder() {
        placeholder?.removeFromSuperview()
        placeholder = nil
        scrollView.isHidden = false
    }

    // MARK: - Правка

    func undoManager(for view: NSTextView) -> UndoManager? {
        undoStack
    }

    func textDidChange(_ notification: Notification) {
        session?.markEdited(document.path)
        invalidateLines()
        textDidChangeHandler()
        pendingEdit?.cancel()
        pendingEdit = Task { [weak self] in
            try? await Task.sleep(for: Self.editDebounce)
            guard !Task.isCancelled, let self, let session = self.session else { return }
            await session.updateChangeMarkers(self.document.path)
            self.scheduleHighlight()
        }
    }

    private func invalidateLines() {
        lineIndexIsStale = true
        gutter.updateThickness()
        gutter.needsDisplay = true
        updateTextWidth()
    }

    private func currentLineIndex() -> LineIndex {
        if lineIndexIsStale {
            lineIndex = LineIndex(textView.string as NSString)
            lineIndexIsStale = false
        }
        return lineIndex
    }

    // MARK: - Подсветка (точка подключения tree-sitter)

    private func scheduleHighlight() {
        guard let session, session.highlighter != nil, document.loadedText != nil else { return }
        highlightTask?.cancel()
        let path = document.path
        let text = textView.string
        highlightTask = Task { [weak self] in
            guard let spans = await session.highlights(for: path), !Task.isCancelled, let self,
                self.textView.string == text
            else { return }
            self.applyHighlight(spans)
        }
    }

    private func applyHighlight(_ spans: [SyntaxSpan]) {
        guard let storage = textView.textStorage else { return }
        // Подчёркивание ⌘ запомнило прежние цвета: после перекраски они устарели.
        (textView as? EditorTextView)?.clearCommandHover()
        let length = storage.length
        storage.beginEditing()
        storage.addAttribute(.foregroundColor, value: NSColor.theme(.syntaxPlain), range: NSRange(location: 0, length: length))
        for span in spans where span.range.lowerBound >= 0 && span.range.upperBound <= length {
            storage.addAttribute(
                .foregroundColor, value: NSColor.theme(span.kind.themeToken),
                range: NSRange(location: span.range.lowerBound, length: span.range.count))
        }
        storage.endEditing()
    }

    // MARK: - Переход к позиции

    private func perform(_ request: RevealRequest) {
        guard placeholder == nil else {
            session?.didReveal(request, in: document.path)
            return
        }
        // Переход выполняется после того, как вью попало в окно и получило размер.
        Task { @MainActor [weak self] in
            guard let self else { return }
            // Здесь, а не выше: запрос может прийти из `init`, когда обработчик ещё не задан.
            self.willRevealHandler()
            let offset = self.currentLineIndex().offset(of: request.position)
            let range = NSRange(location: offset, length: 0)
            self.textView.setSelectedRange(range)
            self.textView.scrollRangeToVisible(range)
            self.focus()
            self.session?.didReveal(request, in: self.document.path)
        }
    }

    // MARK: - Команды клавиатуры

    /// ⌘S — сохранить всё; ⌘F — поиск, ⌘R — замена, ⌘L — переход на строку (keymap JetBrains macOS).
    // MARK: - Команды (реестр команд: EditorCommands)

    // Действия цепочки ответчиков: панель в ней, только пока фокус в тексте вкладки,
    // поэтому ⌘F/⌘R/⌘L недоступны вне редактора и у заглушек.

    @objc func editorFind(_ sender: Any?) {
        guard placeholder == nil else { return }
        runFinder(.showFindInterface)
    }

    /// Замена; у файла только для чтения — поиск.
    @objc func editorReplace(_ sender: Any?) {
        guard placeholder == nil else { return }
        runFinder(textView.isEditable ? .showReplaceInterface : .showFindInterface)
    }

    @objc func editorGoToLine(_ sender: Any?) {
        guard placeholder == nil else { return }
        askGoToLine()
    }

    private func runFinder(_ action: NSTextFinder.Action) {
        let sender = NSMenuItem()
        sender.tag = action.rawValue
        textView.performTextFinderAction(sender)
    }

    private func askGoToLine() {
        guard let window else { return }
        let index = currentLineIndex()
        let caret = textView.selectedRange().location
        let line = index.line(containing: caret)
        let current = "\(line + 1):\(caret - index.starts[line] + 1)"
        EditorDialogs.askGoToLine(current: current, in: window) { [weak self] position in
            guard let self else { return }
            self.session?.reveal(position, in: self.document.path)
        }
    }
}

extension SyntaxKind {
    var themeToken: ThemeToken {
        switch self {
        case .keyword: .syntaxKeyword
        case .string: .syntaxString
        case .number: .syntaxNumber
        case .comment: .syntaxComment
        case .type: .syntaxType
        case .function: .syntaxFunction
        case .property: .syntaxProperty
        case .constant: .syntaxConstant
        case .attribute: .syntaxAttribute
        case .operator: .syntaxOperator
        }
    }
}

/// Заглушка вместо текста.
struct UnsupportedFileView: View {
    let fileName: String
    let reason: UnsupportedReason

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: "doc.questionmark").font(.system(size: 28, weight: .light))
            Text(fileName).font(.system(size: 13, weight: .medium))
            Text(Self.message(for: reason)).font(.system(size: 12))
        }
        .foregroundStyle(Color.theme(.textSecondary))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.theme(.editorBackground))
    }

    static func message(for reason: UnsupportedReason) -> String {
        switch reason {
        case .binary:
            String(localized: "Binary files are not shown", table: "UIWorkspace", comment: "Editor placeholder for a file that cannot be shown")
        case .notUTF8:
            String(localized: "The file encoding is not UTF-8", table: "UIWorkspace", comment: "Editor placeholder for a file that cannot be shown")
        case .tooLarge(let size):
            String(localized: "The file is too large: \(ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file))", table: "UIWorkspace", comment: "Editor placeholder; %@ is a file size")
        }
    }
}

/// Клип-вью редактора: программная прокрутка (`scroll(to:)`) не уходит за границы документа.
/// Высоту неразложенной части TextKit 2 оценивает, и точка, посчитанная по прежней оценке,
/// может оказаться за концом текста; видимая область за концом заставляет TextKit 2 разложить
/// весь документ (10 000 строк за один кадр, память на всю раскладку).
///
/// Прокрутку пользователя (жест, колесо, ползунок) ограничивает сам AppKit, и на время неё точка
/// не трогается: резиновая отдача за край — это тот же `scroll(to:)` из потока прокрутки на каждом
/// кадре, и возврат точки к краю заставлял текст дрожать.
final class EditorClipView: NSClipView {
    private var isLiveScrolling = false
    /// Ширина видимой области зависит от отступов: панель пересчитывает ширину текста.
    var insetsDidChange: () -> Void = {}

    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        let center = NotificationCenter.default
        // Только свои имена: `removeObserver(self)` снял бы и подписки самого NSClipView.
        let start = NSScrollView.willStartLiveScrollNotification
        let end = NSScrollView.didEndLiveScrollNotification
        center.removeObserver(self, name: start, object: nil)
        center.removeObserver(self, name: end, object: nil)
        isLiveScrolling = false
        guard let scrollView = superview as? NSScrollView else { return }
        center.addObserver(self, selector: #selector(liveScrollWillStart), name: start, object: scrollView)
        center.addObserver(self, selector: #selector(liveScrollDidEnd), name: end, object: scrollView)
    }

    /// Вкладку сняли с окна посреди жеста — уведомление о конце может не прийти.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { isLiveScrolling = false }
    }

    @objc private func liveScrollWillStart() { isLiveScrolling = true }

    @objc private func liveScrollDidEnd() { isLiveScrolling = false }

    /// Поле номеров лежит поверх клип-вью и занимает левый отступ, поэтому левый край текста —
    /// начало `-contentInsets.left`. AppKit при смене отступа (первая раскладка, рост поля с
    /// разрядами) начало сам не двигает, и первые символы уезжают под поле.
    override var contentInsets: NSEdgeInsets {
        get { super.contentInsets }
        set {
            let oldLeft = super.contentInsets.left
            let wasAtLeftEdge = bounds.minX <= -oldLeft + 0.5
            super.contentInsets = newValue
            // Тот же отступ не трогает начало: иначе отдача за край во время жеста обрывалась бы.
            if wasAtLeftEdge, newValue.left != oldLeft { super.scroll(to: NSPoint(x: -newValue.left, y: bounds.minY)) }
            insetsDidChange()
        }
    }

    override func scroll(to newOrigin: NSPoint) {
        super.scroll(to: isLiveScrolling ? newOrigin : constrainBoundsRect(NSRect(origin: newOrigin, size: bounds.size)).origin)
    }
}

// MARK: - Show Diff (⌘D)

// Дифф файла вкладки против HEAD. Rollback из редактора не предлагается: несохранённый текст
// вкладки разошёлся бы с откатом на диске.
extension EditorPane: NSMenuItemValidation {
    var projectContext: ProjectContext? {
        (window?.windowController as? MainWindowController)?.context
    }

    @objc func showDiff(_ sender: Any?) {
        guard let context = projectContext else { return }
        ChangeDiffWindows.show(document.path, in: context, projectWindow: window)
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if let symbolResult = validateSymbolItem(menuItem) { return symbolResult }
        guard menuItem.action == #selector(showDiff(_:)) else { return true }
        guard let context = projectContext else { return false }
        return ChangeDiffWindows.source(for: document.path, in: context.repository?.status) != nil
    }
}

/// Текст редактора. `NSTextView` ставит I-курсор в `mouseMoved` (как первый респондер) по всему
/// видимому прямоугольнику, даже под видами поверх него (панель браузеров HTML-вкладки), и
/// перебивает их курсор. Над чужим видом курсор не трогает: его ставит сам вид сверху.
final class EditorTextView: NSTextView {
    /// Тот же контейнер TextKit 2 и размеры, что у вида из `NSTextView.scrollableTextView()`.
    static func replacing(_ original: NSTextView) -> EditorTextView {
        // swiftlint:disable:next force_unwrapping
        let view = EditorTextView(frame: original.frame, textContainer: original.textContainer!)
        view.autoresizingMask = original.autoresizingMask
        view.isVerticallyResizable = original.isVerticallyResizable
        view.isHorizontallyResizable = original.isHorizontallyResizable
        view.minSize = original.minSize
        view.maxSize = original.maxSize
        return view
    }

    /// ⌘-щелчок: Go to Declaration по символу под указателем (`commandClick` получает смещение
    /// UTF-16; `false` — навигации нет, щелчок обычный).
    var commandClick: ((Int) -> Bool)?

    /// Смещение указывает на символ строки; конец текста и перевод строки (щелчок правее конца
    /// строки) — нет.
    static func hitsCharacter(at offset: Int, in text: String) -> Bool {
        let units = text.utf16
        guard offset >= 0, offset < units.count else { return false }
        return units[units.index(units.startIndex, offsetBy: offset)] != 0x0A
    }

    /// ⌘-наведение: диапазон слова (UTF-16) под указателем для подчёркивания, если по нему есть
    /// навигация (получает смещение символа под указателем); `nil` — не подчёркивать.
    var commandHover: ((Int) async -> Range<Int>?)?

    /// Подчёркнутое слово и прежний цвет его участков (вернуть при снятии).
    private struct HoverMark {
        var range: NSRange
        var colors: [(NSRange, Any?)]
    }

    private var hoverMark: HoverMark?
    /// Слово, для которого идёт запрос или показано подчёркивание.
    private var hoverCandidate: Range<Int>?
    private var hoverTask: Task<Void, Never>?
    private var hoverTrackingArea: NSTrackingArea?
    /// Отпускание ⌘ видно и когда текст не первый респондер (`flagsChanged` приходит только ему).
    private var hoverFlagsMonitor: Any?
    private var resignKeyObserver: NSObjectProtocol?

    /// Подчёркнутый диапазон (для тестов и курсора).
    var commandHoverRange: NSRange? { hoverMark?.range }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        guard hoverTrackingArea == nil else { return }
        // mouseMoved приходит и когда текст не первый респондер (фокус в другой панели).
        let area = NSTrackingArea(
            rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self, userInfo: nil)
        addTrackingArea(area)
        hoverTrackingArea = area
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        clearCommandHover()
        if let resignKeyObserver { NotificationCenter.default.removeObserver(resignKeyObserver) }
        resignKeyObserver = nil
        guard let newWindow else { return }
        resignKeyObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification, object: newWindow, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.clearCommandHover() }
        }
    }

    override func flagsChanged(with event: NSEvent) {
        super.flagsChanged(with: event)
        updateCommandHover(flags: event.modifierFlags, locationInWindow: window?.mouseLocationOutsideOfEventStream)
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        clearCommandHover()
    }

    override func keyDown(with event: NSEvent) {
        clearCommandHover()
        super.keyDown(with: event)
    }

    override func scrollWheel(with event: NSEvent) {
        clearCommandHover()
        super.scrollWheel(with: event)
    }

    override func shouldChangeText(in affectedCharRange: NSRange, replacementString: String?) -> Bool {
        clearCommandHover()
        return super.shouldChangeText(in: affectedCharRange, replacementString: replacementString)
    }

    override func cursorUpdate(with event: NSEvent) {
        if hoverMark != nil { NSCursor.pointingHand.set() } else { super.cursorUpdate(with: event) }
    }

    /// Пересчитать подчёркивание для указателя в `locationInWindow` при модификаторах `flags`.
    func updateCommandHover(flags: NSEvent.ModifierFlags, locationInWindow: NSPoint?) {
        guard flags.intersection(.deviceIndependentFlagsMask) == .command, let commandHover,
            let location = locationInWindow, let window, !isCovered(at: location),
            visibleRect.contains(convert(location, from: nil))
        else {
            clearCommandHover()
            return
        }
        let offset = characterIndex(for: window.convertPoint(toScreen: location))
        guard offset != NSNotFound, Self.hitsCharacter(at: offset, in: string),
            let word = SymbolAtPosition.wordRange(in: string, utf16Offset: offset)
        else {
            clearCommandHover()
            return
        }
        if hoverCandidate == word {
            if hoverMark != nil { NSCursor.pointingHand.set() }
            return
        }
        clearCommandHover()
        hoverCandidate = word
        installFlagsMonitor()
        let text = string
        hoverTask = Task { [weak self] in
            let found = await commandHover(word.lowerBound)
            guard let self, !Task.isCancelled, self.hoverCandidate == word, let found, self.string == text,
                NSEvent.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command
            else { return }
            self.showCommandHover(NSRange(location: found.lowerBound, length: found.count))
        }
    }

    /// Подчеркнуть `range` цветом ссылки и показать курсор-палец.
    func showCommandHover(_ range: NSRange) {
        guard let storage = textStorage, NSMaxRange(range) <= storage.length, range.length > 0 else { return }
        if let hoverMark { restore(hoverMark) }
        var colors: [(NSRange, Any?)] = []
        storage.enumerateAttribute(.foregroundColor, in: range) { value, part, _ in colors.append((part, value)) }
        storage.beginEditing()
        storage.addAttributes(
            [
                .underlineStyle: NSUnderlineStyle.single.rawValue,
                .underlineColor: NSColor.theme(.accentForeground),
                .foregroundColor: NSColor.theme(.accentForeground),
            ], range: range)
        storage.endEditing()
        hoverMark = HoverMark(range: range, colors: colors)
        NSCursor.pointingHand.set()
    }

    /// Снять подчёркивание и запрос; курсор — снова I-образный.
    func clearCommandHover() {
        hoverTask?.cancel()
        hoverTask = nil
        hoverCandidate = nil
        if let hoverFlagsMonitor { NSEvent.removeMonitor(hoverFlagsMonitor) }
        hoverFlagsMonitor = nil
        guard let mark = hoverMark else { return }
        hoverMark = nil
        restore(mark)
        NSCursor.iBeam.set()
    }

    private func installFlagsMonitor() {
        guard hoverFlagsMonitor == nil else { return }
        hoverFlagsMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            if event.modifierFlags.intersection(.deviceIndependentFlagsMask) != .command { self?.clearCommandHover() }
            return event
        }
    }

    private func restore(_ mark: HoverMark) {
        guard let storage = textStorage, NSMaxRange(mark.range) <= storage.length else { return }
        storage.beginEditing()
        storage.removeAttribute(.underlineStyle, range: mark.range)
        storage.removeAttribute(.underlineColor, range: mark.range)
        for (part, color) in mark.colors {
            if let color { storage.addAttribute(.foregroundColor, value: color, range: part) } else {
                storage.removeAttribute(.foregroundColor, range: part)
            }
        }
        storage.endEditing()
    }

    override func mouseDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let hovered = hoverMark?.range
        clearCommandHover()
        if flags == .command, let commandClick, !isCovered(at: event.locationInWindow) {
            let point = convert(event.locationInWindow, from: nil)
            // Щелчок по подчёркнутому слову — то же слово (правая половина последней буквы даёт индекс за ним).
            if let hovered, let window {
                let under = characterIndex(for: window.convertPoint(toScreen: event.locationInWindow))
                if NSLocationInRange(under, hovered), commandClick(hovered.location) { return }
            }
            let offset = characterIndexForInsertion(at: point)
            if Self.hitsCharacter(at: offset, in: string), commandClick(offset) { return }
        }
        super.mouseDown(with: event)
    }

    override func mouseMoved(with event: NSEvent) {
        if isCovered(at: event.locationInWindow) {
            clearCommandHover()
            return
        }
        super.mouseMoved(with: event)
        updateCommandHover(flags: event.modifierFlags, locationInWindow: event.locationInWindow)
        // NSTextView ставит I-курсор в mouseMoved; над подчёркнутым словом — палец.
        if hoverMark != nil { NSCursor.pointingHand.set() }
    }

    /// Верхний вид окна в точке — не этот текст и не его потомок.
    func isCovered(at locationInWindow: NSPoint) -> Bool {
        guard let content = window?.contentView else { return false }
        // `hitTest` принимает точку в координатах суперпредставления.
        let point = content.superview?.convert(locationInWindow, from: nil) ?? locationInWindow
        guard let hit = content.hitTest(point) else { return false }
        return !hit.isDescendant(of: self)
    }
}

