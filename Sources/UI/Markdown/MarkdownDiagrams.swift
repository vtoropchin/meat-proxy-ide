import AppKit
import Core

/// Что показать на месте блока схемы; без записи — код как есть.
enum DiagramBlockState {
    case image(NSImage)
    /// Код и под ним строка с причиной.
    case failed(String)
}

extension NSAttributedString.Key {
    /// Номер блока схемы в документе: по нему прокрутка держится на месте при замене кода картинкой.
    static let diagramSlot = NSAttributedString.Key("MeatProxyIDE.diagramSlot")
}

extension DiagramFailure {
    var message: String {
        switch self {
        case .syntax(let detail):
            String(localized: "Diagram syntax error: \(detail)", table: "UIWorkspace", comment: "Markdown preview; %@ is the parser message")
        case .timedOut:
            String(localized: "Diagram rendering timed out", table: "UIWorkspace", comment: "Markdown preview")
        case .textTooLong:
            String(localized: "Diagram text is too long", table: "UIWorkspace", comment: "Markdown preview")
        case .tooManyDiagrams:
            String(localized: "Too many diagrams in the document", table: "UIWorkspace", comment: "Markdown preview")
        case .imageTooLarge:
            String(localized: "Diagram is too large to show", table: "UIWorkspace", comment: "Markdown preview")
        case .unavailable:
            String(localized: "Diagrams cannot be drawn", table: "UIWorkspace", comment: "Markdown preview; the renderer is unavailable")
        }
    }
}

/// Схема вписывается в ширину строки и не растягивается сверх натурального размера.
/// Ширину TextKit спрашивает при каждой раскладке, поэтому пересчёт при изменении окна идёт сам.
final class DiagramAttachmentCell: NSTextAttachmentCell {
    private let diagram: NSImage

    init(diagram: NSImage) {
        self.diagram = diagram
        super.init(imageCell: diagram)
        setAccessibilityLabel(diagram.accessibilityDescription)
    }

    @available(*, unavailable)
    required init(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    static func size(natural: NSSize, available: CGFloat) -> NSSize {
        guard natural.width > 0, available > 0 else { return .zero }
        let scale = min(1, available / natural.width)
        return NSSize(width: (natural.width * scale).rounded(.down), height: (natural.height * scale).rounded(.down))
    }

    nonisolated override func cellSize() -> NSSize {
        MainActor.assumeIsolated { diagram.size }
    }

    nonisolated override func cellBaselineOffset() -> NSPoint {
        .zero
    }

    nonisolated override func cellFrame(
        for textContainer: NSTextContainer, proposedLineFragment lineFrag: NSRect, glyphPosition position: NSPoint,
        characterIndex charIndex: Int
    ) -> NSRect {
        let padding = textContainer.lineFragmentPadding
        return MainActor.assumeIsolated {
            let available = lineFrag.width - position.x - padding
            return NSRect(origin: .zero, size: Self.size(natural: diagram.size, available: available))
        }
    }

    override func draw(withFrame cellFrame: NSRect, in controlView: NSView?) {
        diagram.draw(in: cellFrame, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }

    override func draw(
        withFrame cellFrame: NSRect, in controlView: NSView?, characterIndex charIndex: Int,
        layoutManager: NSLayoutManager
    ) {
        draw(withFrame: cellFrame, in: controlView)
    }
}

/// Позиция в тексте после замены блоков схем: текст вне них не меняется.
enum DiagramAnchor {
    /// Диапазоны схем по номеру блока, в порядке документа.
    static func ranges(in text: NSAttributedString) -> [NSRange] {
        var ranges: [NSRange] = []
        var slot: Int?
        text.enumerateAttribute(.diagramSlot, in: NSRange(location: 0, length: text.length)) { value, range, _ in
            let value = value as? Int
            defer { slot = value }
            guard value != nil else { return }
            if value == slot, !ranges.isEmpty {
                ranges[ranges.count - 1].length += range.length
            } else {
                ranges.append(range)
            }
        }
        return ranges
    }

    static func moved(_ index: Int, from old: [NSRange], to new: [NSRange]) -> Int {
        var shift = 0
        for (before, after) in zip(old, new) {
            if index < before.location { break }
            if index < NSMaxRange(before) {
                // Неизменённый блок (та же длина) читают дальше с того же места.
                return before.length == after.length ? after.location + index - before.location : after.location
            }
            shift += after.length - before.length
        }
        return index + shift
    }
}
