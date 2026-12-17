import AppKit
import Core

/// Плавающая панель иконок браузеров в правом верхнем углу области редактора HTML-вкладки:
/// щелчок по иконке открывает файл в этом браузере.
@MainActor
final class BrowserIconBar: NSView {
    let browsers: [WebBrowser]
    private let open: @MainActor (WebBrowser) -> Void
    private(set) var buttons: [HoverIconButton] = []

    init(
        browsers: [WebBrowser], icon: @MainActor (WebBrowser) -> NSImage = BrowserIcon.image(for:),
        open: @escaping @MainActor (WebBrowser) -> Void
    ) {
        self.browsers = browsers
        self.open = open
        super.init(frame: .zero)
        buttons = browsers.enumerated().map { index, browser in
            let title = String(localized: "Open in \(browser.name)", table: "UIWorkspace", comment: "Tooltip; %@ is a browser name")
            let button = HoverIconButton(frame: .zero)
            button.image = icon(browser)
            button.image?.accessibilityDescription = title
            button.imageScaling = .scaleProportionallyDown
            button.toolTip = title
            button.setAccessibilityLabel(title)
            button.tag = index
            button.target = self
            button.action = #selector(clicked(_:))
            return button
        }
        let stack = NSStackView(views: buttons)
        stack.orientation = .horizontal
        stack.spacing = 2
        stack.edgeInsets = NSEdgeInsets(top: 2, left: 4, bottom: 2, right: 4)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(Command.openInBrowserTitle)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    @objc private func clicked(_ sender: NSButton) {
        open(browsers[sender.tag])
    }

    // Фон поверх текста редактора.
    override func draw(_ dirtyRect: NSRect) {
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 6, yRadius: 6)
        NSColor.theme(.panelBackground).setFill()
        shape.fill()
        NSColor.theme(.separator).setStroke()
        shape.stroke()
    }

    // Под панелью — текст с I-курсором: над ней курсор — стрелка. Курсорные прямоугольники
    // не перебивают текстовый вид под панелью — он ставит I-курсор в `cursorUpdate`/`mouseMoved`
    // своей области отслеживания, поэтому у панели своя область с теми же событиями.
    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .arrow)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if trackingAreas.contains(where: { $0.owner === self }) { return }
        addTrackingArea(
            NSTrackingArea(
                rect: .zero, options: [.cursorUpdate, .mouseMoved, .activeInKeyWindow, .inVisibleRect],
                owner: self))
    }

    override func cursorUpdate(with event: NSEvent) {
        NSCursor.arrow.set()
    }

    override func mouseMoved(with event: NSEvent) {
        NSCursor.arrow.set()
    }
}
