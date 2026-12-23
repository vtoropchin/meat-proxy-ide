import AppKit
import Core

/// Отрендеренный Markdown: только чтение, текст выделяется, ссылки отдаются наружу.
@MainActor
final class MarkdownPreviewView: NSView, NSTextViewDelegate {
    /// Документы длиннее (знаков UTF-16) не рендерятся: разметка целиком дорога по памяти.
    static let maxLength = 1_000_000
    /// Картинки из репозитория: не больше штук и байт на каждую.
    static let maxImages = 40
    static let maxImageBytes = 4 << 20
    static let maxTotalImageBytes = 16 << 20

    let scrollView: NSScrollView
    let textView: NSTextView
    var openLink: (MarkdownLink) -> Void = { _ in }
    var readFile: (RepoPath, Int) async -> [UInt8]? = { _, _ in nil }
    /// Оформление заменено (после правки): прокрутку можно подстроить под исходник.
    var didRender: () -> Void = {}
    /// Прокрутил пользователь (жест, клавиши, якорь) — не перерисовка, не смена размера и не `follow`.
    var didScroll: () -> Void = {}
    private var isAdjusting = false
    private var lastTop: CGFloat = 0
    private var laidOutSize = NSSize.zero

    private let path: RepoPath
    /// `nil` — блоки mermaid показываются кодом.
    private let diagrams: DiagramLibrary?
    /// Последний показанный документ: перерисовать схемы при смене темы.
    private var markdown: String?
    /// Картинки схем по номеру блока: остаются на месте, пока новая не готова.
    private var shownDiagrams: [Int: NSImage] = [:]
    private var theme: DiagramTheme?
    private var hasDiagrams = false
    /// Дорисовка текущего документа; новый документ и закрытие отменяют её очередь.
    private var drawing: Task<Void, Never>?
    /// Окно схемы, открытое щелчком; одно на предпросмотр.
    private(set) var diagramWindow: DiagramWindowController?
    private var anchors: [String: Int] = [:]
    private var generation = 0

    init(path: RepoPath, diagrams: DiagramLibrary? = nil) {
        self.path = path
        self.diagrams = diagrams
        scrollView = NSTextView.scrollableTextView()
        // swiftlint:disable:next force_cast
        textView = scrollView.documentView as! NSTextView
        super.init(frame: .zero)
        // Таблицы и блоки (`NSTextBlock`) рисует только TextKit 1.
        _ = textView.layoutManager
        textView.delegate = self
        textView.isEditable = false
        textView.isSelectable = true
        textView.isRichText = true
        textView.usesFindBar = true
        textView.isIncrementalSearchingEnabled = true
        textView.drawsBackground = true
        textView.backgroundColor = .theme(.editorBackground)
        textView.textContainerInset = NSSize(width: 16, height: 12)
        textView.selectedTextAttributes = [.backgroundColor: NSColor.theme(.editorSelection)]
        textView.linkTextAttributes = [
            .foregroundColor: NSColor.theme(.accentForeground), .cursor: NSCursor.pointingHand,
        ]
        textView.setAccessibilityLabel(String(localized: "Markdown Preview", table: "UIWorkspace", comment: "Accessibility label"))
        scrollView.drawsBackground = true
        scrollView.backgroundColor = .theme(.editorBackground)
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(scrollView)
        NSLayoutConstraint.activate([
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        let clip = scrollView.contentView
        clip.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(
            self, selector: #selector(clipBoundsDidChange), name: NSView.boundsDidChangeNotification, object: clip)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Перерисовать. Позиция прокрутки сохраняется; более поздний вызов отменяет этот.
    func show(_ markdown: String) async {
        generation += 1
        let current = generation
        drawing?.cancel()
        self.markdown = markdown
        guard markdown.utf16.count <= Self.maxLength else {
            apply(
                MarkdownRendering(
                    text: NSAttributedString(
                        string: String(localized: "The document is too large to preview", table: "UIWorkspace", comment: "Markdown preview placeholder"),
                        attributes: [
                            .font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.theme(.textSecondary),
                        ]),
                    anchors: [:]))
            return
        }
        let source = await Task.detached(priority: .userInitiated) { MarkdownSource(markdown) }.value
        let images = await loadImages(source.imageDestinations)
        guard current == generation else { return }
        await showDiagrams(source, images: images, generation: current)
    }

    /// Сначала документ с тем, что уже есть (кэш или прежняя картинка блока), затем схемы
    /// по одной заменяют код.
    private func showDiagrams(_ source: MarkdownSource, images: [String: NSImage], generation current: Int) async {
        let blocks = diagrams == nil ? [] : source.diagrams
        let theme = Self.diagramTheme(for: effectiveAppearance)
        self.theme = theme
        var states: [Int: DiagramBlockState] = [:]
        var pictures: [Int: NSImage] = [:]
        var missing: [(slot: Int, block: MarkdownDiagram)] = []
        for (slot, block) in blocks.enumerated() {
            if let failure = DiagramLibrary.rejection(slot: slot) {
                states[block.identity] = .failed(failure.message)
            } else if let outcome = diagrams?.cached(block.text, theme: theme) {
                states[block.identity] = Self.state(outcome)
                if case .image(let image) = states[block.identity] { pictures[slot] = image }
            } else {
                missing.append((slot, block))
                if let previous = shownDiagrams[slot] {
                    states[block.identity] = .image(previous)
                    pictures[slot] = previous
                }
            }
        }
        shownDiagrams = pictures
        hasDiagrams = !blocks.isEmpty
        var renderer = MarkdownRenderer(images: images)
        renderer.diagrams = states
        apply(renderer.render(source))

        guard !missing.isEmpty else { return }
        let task = Task { [states] in
            await draw(missing, in: source, images: images, states: states, theme: theme, generation: current)
        }
        drawing = task
        await task.value
    }

    private func draw(
        _ missing: [(slot: Int, block: MarkdownDiagram)], in source: MarkdownSource, images: [String: NSImage],
        states: [Int: DiagramBlockState], theme: DiagramTheme, generation current: Int
    ) async {
        var states = states
        for (slot, block) in missing {
            guard let outcome = await diagrams?.render(block.text, theme: theme), current == generation else { return }
            let state = Self.state(outcome)
            states[block.identity] = state
            if case .image(let image) = state { shownDiagrams[slot] = image } else { shownDiagrams[slot] = nil }
            var renderer = MarkdownRenderer(images: images)
            renderer.diagrams = states
            let rendering = renderer.render(source)
            adjusting { replace(with: rendering) }
        }
    }

    private static func state(_ outcome: DiagramLibrary.Outcome) -> DiagramBlockState {
        switch outcome {
        case .success(let diagram):
            guard let image = NSImage(data: diagram.pdf) else { return .failed(DiagramFailure.unavailable.message) }
            image.size = NSSize(width: diagram.width, height: diagram.height)
            image.accessibilityDescription = String(
                localized: "Mermaid diagram", table: "UIWorkspace", comment: "Accessibility label")
            return .image(image)
        case .failure(let failure):
            return .failed(failure.message)
        }
    }

    static func diagramTheme(for appearance: NSAppearance) -> DiagramTheme {
        let scheme = ThemeAppearance(appearance)
        return DiagramTheme(
            isDark: scheme == .dark, background: ThemePalette.palette(for: scheme).color(for: .editorBackground).hex)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        guard let theme, let markdown, hasDiagrams, theme != Self.diagramTheme(for: effectiveAppearance)
        else { return }
        Task { await show(markdown) }
    }

    /// Вкладка закрыта: web view схем больше не нужен.
    func close() {
        generation += 1
        drawing?.cancel()
        hasDiagrams = false
        shownDiagrams = [:]
        diagramWindow?.close()
        diagrams?.releaseIfIdle()
    }

    @objc private func clipBoundsDidChange() {
        let top = scrollView.contentView.bounds.minY
        let moved = top != lastTop
        lastTop = top
        if moved, !isAdjusting { didScroll() }
    }

    /// Смена ширины переносит строки и сдвигает текст — это не прокрутка пользователя.
    override func layout() {
        adjusting {
            super.layout()
            let size = scrollView.contentView.bounds.size
            guard size != laidOutSize else { return }
            laidOutSize = size
            _ = contentHeight
        }
    }

    private func adjusting(_ change: () -> Void) {
        let outer = isAdjusting
        isAdjusting = true
        change()
        isAdjusting = outer
    }

    /// Прокрутка вслед за исходником: `didScroll` не вызывается.
    func follow(toY y: CGFloat) {
        adjusting { scroll(toY: y) }
    }

    /// Замена кода картинкой: видимый текст остаётся на месте, прокрутка исходника не нужна.
    private func replace(with rendering: MarkdownRendering) {
        guard let storage = textView.textStorage, let manager = textView.layoutManager,
            let container = textView.textContainer
        else { return }
        let clip = scrollView.contentView
        let top = clip.bounds.minY
        let inset = textView.textContainerInset.height
        manager.ensureLayout(for: container)
        var anchor: (index: Int, offset: CGFloat)?
        if top > 0, storage.length > 0 {
            let glyph = manager.glyphIndex(for: NSPoint(x: 0, y: top - inset), in: container)
            let index = manager.characterIndexForGlyph(at: glyph)
            anchor = (index, top - manager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).minY - inset)
        }
        let old = DiagramAnchor.ranges(in: storage)
        anchors = rendering.anchors
        storage.setAttributedString(rendering.text)
        guard let anchor, rendering.text.length > 0 else { return scroll(toY: top) }
        manager.ensureLayout(for: container)
        let index = min(DiagramAnchor.moved(anchor.index, from: old, to: DiagramAnchor.ranges(in: storage)), storage.length - 1)
        let glyph = manager.glyphIndexForCharacter(at: index)
        scroll(toY: manager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).minY + inset + anchor.offset)
    }

    /// Картинки только из репозитория: удалённые не загружаются (приватность).
    private func loadImages(_ destinations: [String]) async -> [String: NSImage] {
        var images: [String: NSImage] = [:]
        var total = 0
        for destination in destinations.prefix(Self.maxImages) {
            guard case .file(let file) = MarkdownLink(destination: destination, in: path),
                let bytes = await readFile(file, min(Self.maxImageBytes, Self.maxTotalImageBytes - total)),
                let image = NSImage(data: Data(bytes))
            else { continue }
            images[destination] = image
            total += bytes.count
        }
        return images
    }

    private func apply(_ rendering: MarkdownRendering) {
        let origin = scrollView.contentView.bounds.origin
        anchors = rendering.anchors
        adjusting {
            textView.textStorage?.setAttributedString(rendering.text)
            scroll(toY: origin.y)
        }
        didRender()
    }

    /// ⌘F из меню редактора: поиск по тексту предпросмотра.
    @objc func editorFind(_ sender: Any?) {
        let item = NSMenuItem()
        item.tag = NSTextFinder.Action.showFindInterface.rawValue
        textView.performTextFinderAction(item)
    }

    /// Прокрутить на заголовок с якорем.
    func scroll(toAnchor anchor: String) {
        guard let location = anchors[anchor.lowercased()], let manager = textView.layoutManager,
            let container = textView.textContainer
        else { return }
        let glyphs = manager.glyphRange(
            forCharacterRange: NSRange(location: location, length: 1), actualCharacterRange: nil)
        let rect = manager.boundingRect(forGlyphRange: glyphs, in: container)
        scroll(toY: rect.minY + textView.textContainerInset.height - 8)
    }

    var contentHeight: CGFloat {
        if let manager = textView.layoutManager, let container = textView.textContainer {
            manager.ensureLayout(for: container)
        }
        return textView.frame.height
    }

    func scroll(toY y: CGFloat) {
        let clip = scrollView.contentView
        let limit = max(contentHeight - clip.bounds.height, 0)
        clip.scroll(to: NSPoint(x: 0, y: min(max(y, 0), limit)))
        scrollView.reflectScrolledClipView(clip)
    }

    func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
        let destination = (link as? String) ?? (link as? URL)?.relativeString ?? ""
        let target = MarkdownLink(destination: destination, in: path)
        if case .anchor(let anchor) = target {
            scroll(toAnchor: anchor)
        } else {
            openLink(target)
        }
        return true
    }

    /// Щелчок по схеме: натуральный размер в отдельном окне.
    func textView(
        _ textView: NSTextView, clickedOn cell: any NSTextAttachmentCellProtocol, in cellFrame: NSRect, at charIndex: Int
    ) {
        guard let cell = cell as? DiagramAttachmentCell else { return }
        diagramWindow?.close()
        let controller = DiagramWindowController(diagram: cell.diagram, fileName: path.fileName, owner: window) { [weak self] in
            self?.diagramWindow = nil
        }
        diagramWindow = controller
        controller.present()
    }
}
