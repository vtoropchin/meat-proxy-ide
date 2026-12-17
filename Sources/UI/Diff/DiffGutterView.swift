import AppKit
import Core

/// Жёлоб между панелями (в unified — слева от текста): метки блоков изменений и флажки
/// выбора блоков для коммита. Прокручивается вместе с панелями: смещение задаёт вьюер.
@MainActor
final class DiffGutterView: NSView {
    struct Block: Equatable {
        var rows: Range<Int>
        var kind: DiffRowKind
        var state: SelectionState
    }

    static let width: CGFloat = 26

    /// Подсказка флажка блока: щелчок включает или исключает блок изменений из коммита.
    nonisolated static let checkboxToolTip = String(localized: "Include in Commit", table: "UIGit", comment: "Checkbox tooltip in the diff gutter")

    var blocks: [Block] = [] {
        didSet {
            guard oldValue != blocks else { return }
            needsDisplay = true
            updateToolTips()
        }
    }
    var showsCheckboxes = false {
        didSet {
            guard oldValue != showsCheckboxes else { return }
            needsDisplay = true
            updateToolTips()
        }
    }
    /// Вертикальное смещение прокрутки панелей.
    var scrollOffset: CGFloat = 0 {
        didSet {
            guard oldValue != scrollOffset else { return }
            needsDisplay = true
            updateToolTips()
        }
    }
    /// Прямоугольники флажков с подсказкой (видимые блоки); пересобираются при смене блоков,
    /// прокрутки и размера.
    private(set) var checkboxToolTipRects: [NSRect] = []
    var onToggle: ((Int) -> Void)?
    var onMouseDown: (() -> Void)?

    private let metrics: DiffMetrics
    private let colors = DiffColors()

    init(metrics: DiffMetrics) {
        self.metrics = metrics
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var isFlipped: Bool { true }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        updateToolTips()
    }

    /// Подсказка под точкой `point` (координаты вью): только над флажком, не над всем жёлобом.
    func checkboxToolTip(at point: NSPoint) -> String? {
        checkboxToolTipRects.contains { $0.contains(point) } ? Self.checkboxToolTip : nil
    }

    private func updateToolTips() {
        removeAllToolTips()
        checkboxToolTipRects = []
        guard showsCheckboxes else { return }
        for index in blocks.indices {
            let rect = checkboxRect(forBlock: index)
            guard rect.maxY > 0, rect.minY < bounds.height else { continue }
            checkboxToolTipRects.append(rect)
            addToolTip(rect, owner: self, userData: nil)
        }
    }

    /// Прямоугольник флажка блока в координатах вью.
    func checkboxRect(forBlock index: Int) -> NSRect {
        let size: CGFloat = 12
        let top = CGFloat(blocks[index].rows.lowerBound) * metrics.rowHeight - scrollOffset
        return NSRect(x: (bounds.width - size) / 2, y: top + (metrics.rowHeight - size) / 2, width: size, height: size)
    }

    override func mouseDown(with event: NSEvent) {
        onMouseDown?()
        guard showsCheckboxes else { return }
        let point = convert(event.locationInWindow, from: nil)
        let y = (point.y + scrollOffset) / metrics.rowHeight
        guard y.isFinite, abs(y) < Double(Int32.max) else { return }
        let row = Int(floor(y))
        if let block = blocks.firstIndex(where: { $0.rows.contains(row) }) {
            onToggle?(block)
        }
    }

    override func draw(_ rect: NSRect) {
        // Рисуем только внутри своих границ: при снимке dirtyRect может их превышать.
        let dirtyRect = rect.intersection(bounds)
        guard !dirtyRect.isNull else { return }
        colors.panelBackground.setFill()
        dirtyRect.fill()
        let rowHeight = metrics.rowHeight
        let visible = (dirtyRect.minY + scrollOffset)...(dirtyRect.maxY + scrollOffset)
        for (index, block) in blocks.enumerated() {
            let top = CGFloat(block.rows.lowerBound) * rowHeight
            let bottom = CGFloat(block.rows.upperBound) * rowHeight
            guard bottom >= visible.lowerBound, top <= visible.upperBound else { continue }
            if let color = colors.block(block.kind) {
                color.setFill()
                NSRect(x: 0, y: top - scrollOffset, width: bounds.width, height: max(bottom - top, 2)).fill()
            }
            if showsCheckboxes {
                drawCheckbox(in: checkboxRect(forBlock: index), state: block.state)
            }
        }
        colors.separator.setFill()
        NSRect(x: 0, y: dirtyRect.minY, width: 1, height: dirtyRect.height).fill()
        NSRect(x: bounds.width - 1, y: dirtyRect.minY, width: 1, height: dirtyRect.height).fill()
    }

    private func drawCheckbox(in rect: NSRect, state: SelectionState) {
        let box = NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: 3, yRadius: 3)
        switch state {
        case .off:
            colors.editorBackground.setFill()
            box.fill()
            colors.secondaryText.setStroke()
            box.lineWidth = 1
            box.stroke()
        case .on, .mixed:
            colors.accent.setFill()
            box.fill()
            let mark = NSBezierPath()
            mark.lineWidth = 1.6
            mark.lineCapStyle = .round
            mark.lineJoinStyle = .round
            if state == .on {
                mark.move(to: NSPoint(x: rect.minX + 3, y: rect.midY))
                mark.line(to: NSPoint(x: rect.minX + 5.2, y: rect.maxY - 3))
                mark.line(to: NSPoint(x: rect.maxX - 2.8, y: rect.minY + 3))
            } else {
                mark.move(to: NSPoint(x: rect.minX + 3, y: rect.midY))
                mark.line(to: NSPoint(x: rect.maxX - 3, y: rect.midY))
            }
            colors.accentForeground.setStroke()
            mark.stroke()
        }
    }
}

extension DiffGutterView: NSViewToolTipOwner {
    nonisolated func view(
        _ view: NSView, stringForToolTip tag: NSView.ToolTipTag, point: NSPoint, userData data: UnsafeMutableRawPointer?
    ) -> String {
        Self.checkboxToolTip
    }
}
