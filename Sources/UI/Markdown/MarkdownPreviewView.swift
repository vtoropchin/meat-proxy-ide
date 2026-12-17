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

    private let path: RepoPath
    private var anchors: [String: Int] = [:]
    private var generation = 0

    init(path: RepoPath) {
        self.path = path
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
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Перерисовать. Позиция прокрутки сохраняется; более поздний вызов отменяет этот.
    func show(_ markdown: String) async {
        generation += 1
        let current = generation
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
        var renderer = MarkdownRenderer(images: images)
        apply(renderer.render(source))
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
        textView.textStorage?.setAttributedString(rendering.text)
        scroll(toY: origin.y)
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
}
