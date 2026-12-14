import AppKit

/// Две стороны с перетаскиваемым разделителем; скрытая сторона отдаёт всю ширину другой.
/// `NSSplitView` здесь не годится: в раскладке по ограничениям он схлопывает сторону без
/// собственной ширины и сдвигает разделитель при скрытии сторон.
@MainActor
final class MarkdownSplitView: NSView {
    static let dividerWidth: CGFloat = 5
    private static let minSide: CGFloat = 120

    private let leading: NSView
    private let trailing: NSView
    let divider = DividerView()
    /// Доля ширины левой стороны.
    private(set) var share: CGFloat = 0.5

    init(leading: NSView, trailing: NSView) {
        self.leading = leading
        self.trailing = trailing
        super.init(frame: .zero)
        addSubview(leading)
        addSubview(trailing)
        addSubview(divider)
        divider.drag = { [weak self] x in self?.moveDivider(to: x) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func layout() {
        super.layout()
        let bothVisible = !leading.isHidden && !trailing.isHidden
        divider.isHidden = !bothVisible
        guard bothVisible else {
            leading.frame = bounds
            trailing.frame = bounds
            return
        }
        let width = bounds.width - Self.dividerWidth
        let left = max((width * share).rounded(), 0)
        leading.frame = NSRect(x: 0, y: 0, width: left, height: bounds.height)
        divider.frame = NSRect(x: left, y: 0, width: Self.dividerWidth, height: bounds.height)
        trailing.frame = NSRect(
            x: left + Self.dividerWidth, y: 0, width: max(width - left, 0), height: bounds.height)
    }

    /// Левый край разделителя в координатах вью.
    func moveDivider(to x: CGFloat) {
        let width = bounds.width - Self.dividerWidth
        guard width > 2 * Self.minSide else { return }
        share = min(max(x, Self.minSide), width - Self.minSide) / width
        needsLayout = true
    }

    final class DividerView: NSView {
        var drag: (CGFloat) -> Void = { _ in }

        override func draw(_ dirtyRect: NSRect) {
            NSColor.theme(.editorBackground).setFill()
            bounds.fill()
            NSColor.theme(.hoverBackground).setFill()
            NSRect(x: (bounds.width - 1) / 2, y: 0, width: 1, height: bounds.height).fill()
        }

        override func resetCursorRects() {
            addCursorRect(bounds, cursor: .resizeLeftRight)
        }

        // Без обработки mouseDown AppKit не пришлёт mouseDragged.
        override func mouseDown(with event: NSEvent) {}

        override func mouseDragged(with event: NSEvent) {
            guard let superview else { return }
            drag(superview.convert(event.locationInWindow, from: nil).x - bounds.width / 2)
        }
    }
}
