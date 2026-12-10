import AppKit
import Core
import SwiftUI

/// Содержимое одной вкладки: текст (NSTextView на TextKit 2 с полем номеров и отметок)
/// или заглушка для бинарных и слишком больших файлов. Буфер правки живёт здесь,
/// модели `EditorDocument` он доступен через `textSource`.
@MainActor
final class EditorPane: NSView, NSTextViewDelegate {
    /// Задержка пересчёта отметок и подсветки после правки.
    static let editDebounce: Duration = .milliseconds(250)

    let document: EditorDocument
    private weak var session: EditorSession?

    private let scrollView: NSScrollView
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
        textView = scrollView.documentView as! NSTextView
        gutter = EditorGutterView(scrollView: scrollView, textView: textView)
        super.init(frame: .zero)
        configureTextView()
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(scrollView)
        pin(scrollView)
        gutter.lineIndex = { [weak self] in self?.currentLineIndex() ?? LineIndex() }
        // Панель освобождена — nil: модель возьмёт снимок, а не пустую строку.
        document.textSource = { [weak self] in self?.textView.string }
        track()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Фокус в текст при показе вкладки.
    func focus() {
        guard placeholder == nil else { return }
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

        // Без переноса строк, как в IDE: горизонтальная прокрутка.
        textView.isHorizontallyResizable = true
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.textContainer?.widthTracksTextView = false
        textView.textContainer?.containerSize = NSSize(width: 1_000_000, height: CGFloat.greatestFiniteMagnitude)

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
    }

    private func showPlaceholder(for reason: UnsupportedReason) {
        removePlaceholder()
        let view = NSHostingView(rootView: UnsupportedFileView(fileName: document.title, reason: reason))
        view.translatesAutoresizingMaskIntoConstraints = false
        addSubview(view)
        pin(view)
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
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard flags == .command, let key = event.charactersIgnoringModifiers?.lowercased() else {
            return super.performKeyEquivalent(with: event)
        }
        let textHasFocus = window?.firstResponder === textView && placeholder == nil
        switch key {
        case "s":
            guard let session else { return false }
            Task { await session.saveAll() }
            return true
        case "f" where textHasFocus:
            runFinder(.showFindInterface)
            return true
        case "r" where textHasFocus && textView.isEditable:
            runFinder(.showReplaceInterface)
            return true
        case "l" where textHasFocus:
            askGoToLine()
            return true
        default:
            return super.performKeyEquivalent(with: event)
        }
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
            "Бинарный файл не показывается"
        case .notUTF8:
            "Кодировка файла не UTF-8"
        case .tooLarge(let size):
            "Файл слишком большой: \(ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file))"
        }
    }
}
