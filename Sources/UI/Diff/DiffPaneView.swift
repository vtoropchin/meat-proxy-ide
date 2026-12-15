import AppKit
import Core

/// Диапазон строк по вертикальному диапазону: чистая функция, безопасная для NaN, бесконечности,
/// нулевой высоты строки, отрицательных координат и пустого документа.
nonisolated enum DiffRowRange {
    /// Включительные границы строк `0..<count`, пересекающих `minY...maxY`; nil — рисовать нечего.
    static func visibleRows(minY: CGFloat, maxY: CGFloat, rowHeight: CGFloat, count: Int) -> ClosedRange<Int>? {
        guard count > 0, rowHeight.isFinite, rowHeight > 0, minY.isFinite, maxY.isFinite, maxY >= minY
        else { return nil }
        let top = floor(minY / rowHeight)
        let bottom = ceil(maxY / rowHeight)
        guard top.isFinite, bottom.isFinite, bottom >= 0, top <= Double(count - 1) else { return nil }
        let first = Int(max(top, 0))
        let last = Int(min(bottom, Double(count - 1)))
        return first <= last ? first...last : nil
    }

    /// Строка под координатой `y`; nil — вне документа или некорректный ввод.
    static func row(at y: CGFloat, rowHeight: CGFloat, count: Int) -> Int? {
        guard count > 0, rowHeight.isFinite, rowHeight > 0, y.isFinite else { return nil }
        let row = floor(y / rowHeight)
        guard row >= 0, row < Double(count) else { return nil }
        return Int(row)
    }
}

/// Метрики моноширинного текста вьюера: высота строки и ширина символа.
@MainActor
struct DiffMetrics {
    let font: NSFont
    let rowHeight: CGFloat
    let charWidth: CGFloat
    let textInset: CGFloat = 6

    init(font: NSFont) {
        self.font = font
        rowHeight = ceil(font.ascender - font.descender + font.leading) + 4
        charWidth = ceil(("M" as NSString).size(withAttributes: [.font: font]).width * 100) / 100
    }

    static let tabWidth = 4
}

/// Цвета вьюера из дизайн-токенов. Цвета динамические: смена темы применяется при отрисовке.
@MainActor
struct DiffColors {
    let editorBackground = NSColor.theme(.editorBackground)
    let panelBackground = NSColor.theme(.panelBackground)
    let text = NSColor.theme(.syntaxPlain)
    let secondaryText = NSColor.theme(.textSecondary)
    let lineNumber = NSColor.theme(.editorLineNumber)
    let separator = NSColor.theme(.separator)
    let inserted = NSColor.theme(.diffInsertedBackground)
    let deleted = NSColor.theme(.diffDeletedBackground)
    let modified = NSColor.theme(.diffModifiedBackground)
    let inlineInserted = NSColor.theme(.diffInlineInserted)
    let inlineDeleted = NSColor.theme(.diffInlineDeleted)
    let focus = NSColor.theme(.focusRing)
    let accent = NSColor.theme(.accent)
    let accentForeground = NSColor.theme(.accentForeground)

    /// Цвет класса подсветки синтаксиса: токены `syntax*` темы.
    func syntax(_ kind: SyntaxKind) -> NSColor {
        NSColor.theme(kind.themeToken)
    }

    func background(_ background: DiffPaneLine.Background) -> NSColor? {
        switch background {
        case .none: nil
        case .inserted: inserted
        case .deleted: deleted
        case .modified: modified
        case .gap: panelBackground
        case .filler(let kind):
            switch kind {
            case .inserted: inserted.withAlphaComponent(0.45)
            case .deleted: deleted.withAlphaComponent(0.45)
            case .modified: modified.withAlphaComponent(0.45)
            case .unchanged, .gap: nil
            }
        }
    }

    /// Цвет блока для жёлоба: по виду блока.
    func block(_ kind: DiffRowKind) -> NSColor? {
        switch kind {
        case .inserted: inserted
        case .deleted: deleted
        case .modified: modified
        case .unchanged, .gap: nil
        }
    }
}

/// Одна панель текста диффа: рисует только видимые строки, поэтому файл в тысячи строк
/// открывается без построения тысяч вью. Высота — все строки, прокрутку даёт `NSScrollView`.
@MainActor
final class DiffPaneView: NSView {
    var lines: [DiffPaneLine] = [] {
        didSet {
            numberColumnWidth = Self.numberColumnWidth(for: lines, metrics: metrics)
            contentWidth = Self.contentWidth(for: lines, metrics: metrics) + gutterWidth
            needsDisplay = true
        }
    }
    /// Строки текущего блока изменений (рамка навигации F7).
    var highlightedRows: Range<Int>? {
        didSet { if oldValue != highlightedRows { needsDisplay = true } }
    }
    /// Щелчок мышью; аргумент — строка под курсором (`nil` — ниже последней).
    var onMouseDown: ((Int?) -> Void)?

    let metrics: DiffMetrics
    private let colors = DiffColors()
    private(set) var contentWidth: CGFloat = 0
    private var numberColumnWidth: CGFloat = 0

    init(metrics: DiffMetrics) {
        self.metrics = metrics
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { true }

    /// Высота содержимого: все строки.
    var contentHeight: CGFloat { CGFloat(lines.count) * metrics.rowHeight }

    private var gutterWidth: CGFloat {
        let columns = CGFloat(lines.first?.numbers.count ?? 1)
        return columns * numberColumnWidth + metrics.textInset
    }

    /// Строка под точкой (в координатах вью).
    func row(at y: CGFloat) -> Int? {
        DiffRowRange.row(at: y, rowHeight: metrics.rowHeight, count: lines.count)
    }

    override func mouseDown(with event: NSEvent) {
        onMouseDown?(row(at: convert(event.locationInWindow, from: nil).y))
        super.mouseDown(with: event)
    }

    override func draw(_ rect: NSRect) {
        // Рисуем только внутри своих границ: при снимке dirtyRect может их превышать.
        // Вне границ (резиновая прокрутка выше верха) пересечение — CGRectNull с бесконечным origin.
        let dirtyRect = rect.intersection(bounds)
        guard !dirtyRect.isNull else { return }
        colors.editorBackground.setFill()
        dirtyRect.fill()
        let rowHeight = metrics.rowHeight
        guard let visible = DiffRowRange.visibleRows(
            minY: dirtyRect.minY, maxY: dirtyRect.maxY, rowHeight: rowHeight, count: lines.count)
        else { return }
        let first = visible.lowerBound
        let last = visible.upperBound

        let paragraph = NSMutableParagraphStyle()
        paragraph.defaultTabInterval = metrics.charWidth * CGFloat(DiffMetrics.tabWidth)
        paragraph.tabStops = []
        paragraph.lineBreakMode = .byClipping
        let textAttributes: [NSAttributedString.Key: Any] = [
            .font: metrics.font, .foregroundColor: colors.text, .paragraphStyle: paragraph,
        ]
        let numberAttributes: [NSAttributedString.Key: Any] = [
            .font: metrics.font, .foregroundColor: colors.lineNumber,
        ]
        let columns = lines[first].numbers.count
        let textX = CGFloat(columns) * numberColumnWidth + metrics.textInset
        let textBaselineInset = (rowHeight - (metrics.font.ascender - metrics.font.descender)) / 2

        for index in first...last {
            let line = lines[index]
            let rowRect = NSRect(x: dirtyRect.minX, y: CGFloat(index) * rowHeight, width: dirtyRect.width, height: rowHeight)
            if let background = colors.background(line.background) {
                background.setFill()
                rowRect.fill()
            }
            if line.background == .gap {
                let dots = NSAttributedString(string: "⋯", attributes: [
                    .font: metrics.font, .foregroundColor: colors.secondaryText,
                ])
                dots.draw(at: NSPoint(x: textX, y: rowRect.minY + textBaselineInset))
                continue
            }
            for (column, number) in line.numbers.enumerated() {
                guard let number else { continue }
                let label = NSAttributedString(string: String(number), attributes: numberAttributes)
                let x = CGFloat(column + 1) * numberColumnWidth - label.size().width - metrics.textInset
                label.draw(at: NSPoint(x: x, y: rowRect.minY + textBaselineInset))
            }
            guard !line.text.isEmpty else { continue }
            let text = NSMutableAttributedString(string: line.text, attributes: textAttributes)
            let inlineColor = line.inlineIsDeletion ? colors.inlineDeleted : colors.inlineInserted
            let length = text.length
            for span in line.syntax where span.range.lowerBound >= 0 && span.range.upperBound <= length {
                text.addAttribute(
                    .foregroundColor, value: colors.syntax(span.kind),
                    range: NSRange(location: span.range.lowerBound, length: span.range.count))
            }
            for range in line.inline where range.lowerBound < length {
                let clamped = NSRange(location: range.lowerBound, length: min(range.upperBound, length) - range.lowerBound)
                text.addAttribute(.backgroundColor, value: inlineColor, range: clamped)
            }
            text.draw(at: NSPoint(x: textX, y: rowRect.minY + textBaselineInset))
        }

        // Разделитель номеров и текста.
        colors.separator.setFill()
        NSRect(x: CGFloat(columns) * numberColumnWidth, y: dirtyRect.minY, width: 1, height: dirtyRect.height).fill()

        if let highlighted = highlightedRows, !highlighted.isEmpty {
            colors.focus.setFill()
            let top = CGFloat(highlighted.lowerBound) * rowHeight
            let bottom = CGFloat(highlighted.upperBound) * rowHeight
            NSRect(x: dirtyRect.minX, y: top, width: dirtyRect.width, height: 1).fill()
            NSRect(x: dirtyRect.minX, y: bottom - 1, width: dirtyRect.width, height: 1).fill()
        }
    }

    // MARK: Размеры

    private static func numberColumnWidth(for lines: [DiffPaneLine], metrics: DiffMetrics) -> CGFloat {
        var maxNumber = 0
        for line in lines {
            for case let number? in line.numbers where number > maxNumber { maxNumber = number }
        }
        let digits = max(3, String(maxNumber).count)
        return CGFloat(digits) * metrics.charWidth + 2 * metrics.textInset
    }

    /// Ширина самой длинной строки (табуляция — `tabWidth` символов, моноширинный шрифт).
    private static func contentWidth(for lines: [DiffPaneLine], metrics: DiffMetrics) -> CGFloat {
        var maxColumns = 0
        for line in lines {
            var columns = 0
            for unit in line.text.utf16 {
                columns += unit == 0x09 ? DiffMetrics.tabWidth : 1
            }
            if columns > maxColumns { maxColumns = columns }
        }
        return CGFloat(maxColumns) * metrics.charWidth + 2 * metrics.textInset
    }
}
