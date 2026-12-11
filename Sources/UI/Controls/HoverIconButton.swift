import AppKit

/// Кнопка AppKit без видимого названия (значок): под курсором фон подсвечивается
/// скруглённым прямоугольником, при нажатии — сильнее; недоступная кнопка не подсвечивается.
/// Курсор остаётся стрелкой, анимации нет. Цвета и правило состояний — `IconButtonState`.
/// Правило — `docs/panels.md`.
@MainActor
final class HoverIconButton: NSButton {
    private(set) var isHovering = false
    private var isTrackingPress = false
    private var hoverArea: NSTrackingArea?

    /// Текущее состояние подсветки.
    var visualState: IconButtonState {
        .resolve(isEnabled: isEnabled, isHovering: isHovering, isPressed: isTrackingPress || isHighlighted)
    }

    /// Значок с названием для VoiceOver и подсказкой; без рамки, поверх рисуется подсветка.
    convenience init(symbol: String, title: String, toolTip: String? = nil) {
        self.init(frame: .zero)
        image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
        self.toolTip = toolTip ?? title
        setAccessibilityLabel(title)
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setUp()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setUp()
    }

    private func setUp() {
        title = ""
        imagePosition = .imageOnly
        isBordered = false
        bezelStyle = .accessoryBarAction
    }

    override var isEnabled: Bool {
        didSet {
            guard isEnabled != oldValue else { return }
            isHovering = isEnabled && pointerIsInside
            needsDisplay = true
        }
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: IconButtonMetrics.size, height: IconButtonMetrics.size)
    }

    // MARK: Подсветка

    override func draw(_ dirtyRect: NSRect) {
        let state = visualState
        if state.fillOpacity > 0 {
            NSColor.iconButtonFill(state).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: IconButtonMetrics.cornerRadius, yRadius: IconButtonMetrics.cornerRadius).fill()
        }
        super.draw(dirtyRect)
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return super.mouseDown(with: event) }
        // `super.mouseDown` держит цикл отслеживания до отпускания кнопки мыши.
        isTrackingPress = true
        display()
        super.mouseDown(with: event)
        isTrackingPress = false
        isHovering = pointerIsInside
        needsDisplay = true
    }

    // MARK: Отслеживание курсора

    override func updateTrackingAreas() {
        if let hoverArea { removeTrackingArea(hoverArea) }
        let area = NSTrackingArea(
            rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area)
        hoverArea = area
        super.updateTrackingAreas()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        isTrackingPress = false
        isHovering = false
        needsDisplay = true
    }

    override func mouseEntered(with event: NSEvent) {
        isHovering = true
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        isHovering = false
        needsDisplay = true
    }

    /// Курсор над кнопкой сейчас (без события): нужно после включения кнопки и отпускания мыши.
    private var pointerIsInside: Bool {
        guard let window, window.isVisible else { return false }
        return bounds.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil))
    }
}
