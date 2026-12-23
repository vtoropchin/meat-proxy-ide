import AppKit
import Core

/// Схема в натуральном размере: прокрутка, масштаб жестом и командами Zoom In / Zoom Out.
final class DiagramScrollView: NSScrollView {
    static let zoomStep: CGFloat = 1.25

    init(diagram: NSImage) {
        super.init(frame: .zero)
        contentView = CenteringClipView()
        documentView = DiagramCanvas(diagram: diagram)
        drawsBackground = true
        backgroundColor = .theme(.editorBackground)
        hasHorizontalScroller = true
        hasVerticalScroller = true
        autohidesScrollers = true
        allowsMagnification = true
        // Схема предельной ширины (10 000 pt) при наименьшем масштабе видна целиком.
        minMagnification = 0.1
        maxMagnification = 8
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Середина видимой части остаётся на месте.
    func zoom(by factor: CGFloat) {
        let visible = contentView.bounds
        setMagnification(magnification * factor, centeredAt: NSPoint(x: visible.midX, y: visible.midY))
    }
}

/// Документ меньше видимой области стоит по центру, а не в углу.
private final class CenteringClipView: NSClipView {
    override func constrainBoundsRect(_ proposedBounds: NSRect) -> NSRect {
        var bounds = super.constrainBoundsRect(proposedBounds)
        guard let frame = documentView?.frame else { return bounds }
        if frame.width < bounds.width { bounds.origin.x = frame.midX - bounds.width / 2 }
        if frame.height < bounds.height { bounds.origin.y = frame.midY - bounds.height / 2 }
        return bounds
    }
}

private final class DiagramCanvas: NSView {
    private let diagram: NSImage

    init(diagram: NSImage) {
        // Копия без кэша растра: PDF рисуется заново в текущем масштабе, кэш текста не меняется.
        let vector = diagram.copy() as? NSImage ?? diagram
        vector.cacheMode = .never
        self.diagram = vector
        super.init(frame: NSRect(origin: .zero, size: diagram.size))
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel(diagram.accessibilityDescription)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var isFlipped: Bool { true }

    /// `NSScrollView` отдаёт фокус документу; без этого он остался бы у окна.
    override var acceptsFirstResponder: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        diagram.draw(in: bounds, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }
}

/// Окно с Esc = закрыть. Схема не разбирает ввод текста, поэтому Esc приходит как `keyDown`,
/// а не готовым `cancelOperation` (в окне Push его присылает SwiftUI).
private final class DiagramWindow: NSWindow {
    override func keyDown(with event: NSEvent) {
        if event.charactersIgnoringModifiers == "\u{1b}" {
            cancelOperation(nil)
        } else {
            super.keyDown(with: event)
        }
    }

    override func cancelOperation(_ sender: Any?) {
        close()
    }
}

/// Окно одной схемы. Показывает её такой, какой она была при щелчке; закрывается вместе с окном проекта.
@MainActor
final class DiagramWindowController: NSWindowController, NSWindowDelegate, NSMenuItemValidation {
    static let minContentSize = NSSize(width: 480, height: 320)

    let scrollView: DiagramScrollView
    private let onClose: () -> Void
    private var ownerObserver: (any NSObjectProtocol)?

    init(diagram: NSImage, fileName: String, owner: NSWindow?, onClose: @escaping () -> Void) {
        scrollView = DiagramScrollView(diagram: diagram)
        self.onClose = onClose
        let screen = (owner?.screen ?? NSScreen.main)?.visibleFrame.size ?? NSSize(width: 1200, height: 800)
        let window = DiagramWindow(
            contentRect: NSRect(origin: .zero, size: Self.contentSize(natural: diagram.size, screen: screen)),
            styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.tabbingMode = .disallowed
        window.backgroundColor = .theme(.editorBackground)
        window.title = String(
            localized: "Diagram — \(fileName)", table: "UIWorkspace", comment: "Diagram window title; %@ is a file name")
        window.contentMinSize = Self.minContentSize
        super.init(window: window)
        window.delegate = self
        window.contentView = scrollView
        window.initialFirstResponder = scrollView.documentView
        window.makeFirstResponder(scrollView.documentView)
        window.center()
        // Начало схемы — слева сверху.
        scrollView.layoutSubtreeIfNeeded()
        let clip = scrollView.contentView
        clip.scroll(to: clip.constrainBoundsRect(NSRect(origin: .zero, size: clip.bounds.size)).origin)
        scrollView.reflectScrolledClipView(clip)
        if let owner {
            ownerObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.willCloseNotification, object: owner, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.close() }
            }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Натуральный размер, но не больше 90 % экрана.
    static func contentSize(natural: NSSize, screen: NSSize) -> NSSize {
        NSSize(
            width: max(min(natural.width, (screen.width * 0.9).rounded(.down)), minContentSize.width),
            height: max(min(natural.height, (screen.height * 0.9).rounded(.down)), minContentSize.height))
    }

    func present() {
        window?.makeKeyAndOrderFront(nil)
    }

    @objc func diagramZoomIn(_ sender: Any?) {
        scrollView.zoom(by: DiagramScrollView.zoomStep)
    }

    @objc func diagramZoomOut(_ sender: Any?) {
        scrollView.zoom(by: 1 / DiagramScrollView.zoomStep)
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(diagramZoomIn(_:)): scrollView.magnification < scrollView.maxMagnification
        case #selector(diagramZoomOut(_:)): scrollView.magnification > scrollView.minMagnification
        default: true
        }
    }

    func windowWillClose(_ notification: Notification) {
        if let ownerObserver { NotificationCenter.default.removeObserver(ownerObserver) }
        ownerObserver = nil
        onClose()
    }
}
