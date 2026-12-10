import AppKit
import Core

/// Поле слева от текста: номера строк и отметки изменений относительно HEAD.
/// Рисует только видимые строки (фрагменты TextKit 2 в видимой области).
@MainActor
final class EditorGutterView: NSRulerView {
    private static let markerWidth: CGFloat = 3
    private static let padding: CGFloat = 8

    weak var textView: NSTextView?
    /// Индекс строк буфера; поставляет панель.
    var lineIndex: () -> LineIndex = { LineIndex() }

    private var lineKinds: [Int: LineChangeMarker.Kind] = [:]
    private var deletions: Set<Int> = []

    init(scrollView: NSScrollView, textView: NSTextView) {
        self.textView = textView
        super.init(scrollView: scrollView, orientation: .verticalRuler)
        clientView = textView
        ruleThickness = 40
        // С macOS 14 вью не обрезаются по границам по умолчанию.
        clipsToBounds = true
    }

    @available(*, unavailable)
    required init(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var isFlipped: Bool { true }

    func setMarkers(_ markers: [LineChangeMarker]) {
        var kinds: [Int: LineChangeMarker.Kind] = [:]
        var deleted: Set<Int> = []
        for marker in markers {
            if marker.kind == .deleted {
                deleted.insert(marker.lines.lowerBound)
            } else {
                for line in marker.lines { kinds[line] = marker.kind }
            }
        }
        guard kinds != lineKinds || deleted != deletions else { return }
        lineKinds = kinds
        deletions = deleted
        needsDisplay = true
    }

    /// Ширина под число разрядов последней строки.
    func updateThickness() {
        guard let font = textView?.font else { return }
        let digits = max(3, String(lineIndex().lineCount).count)
        let digitWidth = ("8" as NSString).size(withAttributes: [.font: Self.numberFont(for: font)]).width
        let thickness = ceil(CGFloat(digits) * digitWidth + Self.padding * 2 + Self.markerWidth)
        if abs(thickness - ruleThickness) > 0.5 { ruleThickness = thickness }
    }

    override func draw(_ dirtyRect: NSRect) {
        // dirtyRect линейки бывает шире её самой; без обрезки заливка закрасит текст редактора.
        NSColor.theme(.editorBackground).setFill()
        bounds.intersection(dirtyRect).fill()
        drawHashMarksAndLabels(in: dirtyRect)
    }

    override func drawHashMarksAndLabels(in rect: NSRect) {
        guard let textView, let layoutManager = textView.textLayoutManager,
            let contentManager = layoutManager.textContentManager, let font = textView.font
        else { return }
        let index = lineIndex()
        let visible = textView.visibleRect
        let origin = textView.textContainerOrigin
        let attributes: [NSAttributedString.Key: Any] = [
            .font: Self.numberFont(for: font), .foregroundColor: NSColor.theme(.editorLineNumber),
        ]
        let documentStart = contentManager.documentRange.location
        // Начало — видимая строка; если она ещё не размечена (прыжок прокруткой), то начало
        // области просмотра TextKit 2, но не начало документа: `.ensuresLayout` от него
        // разметил бы весь файл до видимого места.
        let start = layoutManager.textLayoutFragment(for: CGPoint(x: 0, y: visible.minY - origin.y))?
            .rangeInElement.location
            ?? layoutManager.textViewportLayoutController.viewportRange?.location
            ?? documentStart
        var lastLine = -1
        var lastBottom: CGFloat = 0

        layoutManager.enumerateTextLayoutFragments(from: start, options: [.ensuresLayout]) { fragment in
            let frame = fragment.layoutFragmentFrame
            if frame.minY + origin.y > visible.maxY { return false }
            let offset = contentManager.offset(from: documentStart, to: fragment.rangeInElement.location)
            let line = index.line(containing: offset)
            let top = self.convert(NSPoint(x: 0, y: frame.minY + origin.y), from: textView).y
            let height = fragment.textLineFragments.first?.typographicBounds.height ?? frame.height
            self.drawLine(line, top: top, lineHeight: height, fragmentHeight: frame.height, attributes: attributes)
            lastLine = line
            lastBottom = self.convert(NSPoint(x: 0, y: frame.maxY + origin.y), from: textView).y
            return true
        }
        // Удаление после последней строки рисуется у её нижнего края.
        if lastLine >= 0, deletions.contains(lastLine + 1) {
            drawDeletion(at: lastBottom)
        }
    }

    private func drawLine(
        _ line: Int, top: CGFloat, lineHeight: CGFloat, fragmentHeight: CGFloat,
        attributes: [NSAttributedString.Key: Any]
    ) {
        let number = String(line + 1) as NSString
        let size = number.size(withAttributes: attributes)
        let x = bounds.width - Self.padding - Self.markerWidth - size.width
        number.draw(at: NSPoint(x: x, y: top + (lineHeight - size.height) / 2), withAttributes: attributes)

        if let kind = lineKinds[line] {
            NSColor.theme(kind == .added ? .diffInsertedGutter : .diffModifiedGutter).setFill()
            NSRect(x: bounds.width - Self.markerWidth - 1, y: top, width: Self.markerWidth, height: fragmentHeight).fill()
        }
        if deletions.contains(line) {
            drawDeletion(at: top)
        }
    }

    /// Треугольник на границе строк: здесь удалены строки HEAD.
    private func drawDeletion(at y: CGFloat) {
        let size: CGFloat = 4
        let right = bounds.width - 1
        let path = NSBezierPath()
        path.move(to: NSPoint(x: right - size * 2, y: y))
        path.line(to: NSPoint(x: right, y: y - size))
        path.line(to: NSPoint(x: right, y: y + size))
        path.close()
        NSColor.theme(.diffDeletedGutter).setFill()
        path.fill()
    }

    private static func numberFont(for font: NSFont) -> NSFont {
        NSFont.monospacedDigitSystemFont(ofSize: max(9, font.pointSize - 2), weight: .regular)
    }
}
