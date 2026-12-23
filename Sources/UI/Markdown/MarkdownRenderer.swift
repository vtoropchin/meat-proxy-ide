import AppKit
import Core

/// Разобранный Markdown (`AttributedString` из Foundation): разбирается вне главного потока,
/// оформление строится на главном.
struct MarkdownSource: Sendable {
    let attributed: AttributedString

    init(_ markdown: String) {
        let options = AttributedString.MarkdownParsingOptions(
            allowsExtendedAttributes: true, interpretedSyntax: .full, failurePolicy: .returnPartiallyParsedIfPossible)
        attributed = (try? AttributedString(markdown: markdown, options: options)) ?? AttributedString(markdown)
    }

    /// Блоки схем в порядке документа.
    var diagrams: [MarkdownDiagram] {
        var result: [MarkdownDiagram] = []
        for run in attributed.runs {
            guard let component = run.presentationIntent?.components.first,
                case .codeBlock(let hint) = component.kind, DiagramSource.isDiagram(languageHint: hint)
            else { continue }
            var text = String(attributed[run.range].characters)
            if result.last?.identity == component.identity {
                result[result.count - 1].text += text
            } else {
                if text.hasSuffix("\n") { text.removeLast() }
                result.append(MarkdownDiagram(identity: component.identity, text: text))
            }
        }
        return result
    }

    /// Адреса картинок в порядке появления, без повторов.
    var imageDestinations: [String] {
        var seen: Set<String> = []
        return attributed.runs.compactMap { run in
            guard let destination = run.imageURL?.relativeString, seen.insert(destination).inserted else { return nil }
            return destination
        }
    }
}

/// Блок кода с языком mermaid.
struct MarkdownDiagram: Equatable {
    /// `identity` блока в `presentationIntent`.
    let identity: Int
    var text: String
}

/// Оформленный документ: текст для `NSTextView` и позиции заголовков для якорей.
struct MarkdownRendering {
    let text: NSAttributedString
    let anchors: [String: Int]
}

/// Строит `NSAttributedString` из разобранного Markdown: блоки по `presentationIntent`,
/// внутристрочное оформление по `inlinePresentationIntent`. Таблицы, цитаты и блоки кода —
/// `NSTextBlock` (TextKit 1). Цвета — токены темы.
@MainActor
struct MarkdownRenderer {
    private static let bodySize: CGFloat = 14
    private static let headingSizes: [CGFloat] = [24, 20, 17, 15, 14, 13]
    private static let listIndent: CGFloat = 24
    private static let maxImageWidth: CGFloat = 640

    /// Картинки по адресу из документа; остальные показываются как alt-текст.
    var images: [String: NSImage] = [:]
    /// Схемы по `identity` блока кода; блок без записи выводится кодом.
    var diagrams: [Int: DiagramBlockState] = [:]
    private var diagramSlots: [Int: Int] = [:]

    private let output = NSMutableAttributedString()
    private var anchors: [String: Int] = [:]
    private var slugs = MarkdownHeadingSlugs()
    private var quotes: [Int: NSTextBlock] = [:]
    private var tables: [Int: NSTextTable] = [:]
    private var codeBlocks: [Int: NSTextBlock] = [:]
    private var markedItems: Set<Int> = []
    /// Таблица, ячейки которой сейчас выводятся. Foundation не отдаёт пустые ячейки, а без
    /// них TextKit ставит соседние не в свой столбец, поэтому пропуски заполняются здесь.
    private var openTable: OpenTable?

    init(images: [String: NSImage] = [:]) {
        self.images = images
    }

    mutating func render(_ source: MarkdownSource) -> MarkdownRendering {
        for (slot, diagram) in source.diagrams.enumerated() { diagramSlots[diagram.identity] = slot }
        var intent: PresentationIntent?
        var runs: [AttributedString.Runs.Run] = []
        var started = false
        for run in source.attributed.runs {
            if started, run.presentationIntent != intent {
                appendBlock(runs, intent: intent, in: source.attributed)
                runs = []
            }
            intent = run.presentationIntent
            runs.append(run)
            started = true
        }
        if started { appendBlock(runs, intent: intent, in: source.attributed) }
        closeTable()
        // Последний перевод строки дал бы пустую строку внизу; у ячейки таблицы он нужен.
        if output.string.hasSuffix("\n"), !endsWithTableCell {
            output.deleteCharacters(in: NSRange(location: output.length - 1, length: 1))
        }
        return MarkdownRendering(text: output, anchors: anchors)
    }

    // MARK: - Блоки

    /// Свойства блока, собранные из цепочки `presentationIntent` (от внутреннего к внешнему).
    private struct Block {
        var headerLevel: Int?
        var codeIdentity: Int?
        var isThematicBreak = false
        var quoteIdentities: [Int] = []  // от внешней цитаты к внутренней
        var listDepth = 0
        var item: (identity: Int, ordinal: Int, ordered: Bool)?
        var table: (identity: Int, columns: [PresentationIntent.TableColumn])?
        var row = 0
        var column: Int?

        init(_ intent: PresentationIntent?) {
            let components = intent?.components ?? []
            for (index, component) in components.enumerated() {
                switch component.kind {
                case .header(let level): headerLevel = level
                case .codeBlock: codeIdentity = component.identity
                case .thematicBreak: isThematicBreak = true
                case .blockQuote: quoteIdentities.insert(component.identity, at: 0)
                case .listItem(let ordinal):
                    listDepth += 1
                    if item == nil {
                        var ordered = false
                        if index + 1 < components.count, case .orderedList = components[index + 1].kind { ordered = true }
                        item = (component.identity, ordinal, ordered)
                    }
                case .table(let columns): table = (component.identity, columns)
                case .tableRow(let index): row = index
                case .tableCell(let index): column = index
                default: break
                }
            }
        }
    }

    private mutating func appendBlock(
        _ runs: [AttributedString.Runs.Run], intent: PresentationIntent?, in source: AttributedString
    ) {
        let block = Block(intent)
        if openTable?.identity != block.table?.identity { closeTable() }
        let paragraph = NSMutableParagraphStyle()
        paragraph.paragraphSpacing = 8
        paragraph.lineSpacing = 2
        var blocks: [NSTextBlock] = block.quoteIdentities.map { quoteBlock($0) }
        var font = NSFont.systemFont(ofSize: Self.bodySize)
        var color: NSColor = block.quoteIdentities.isEmpty ? .theme(.textPrimary) : .theme(.textSecondary)

        if let level = block.headerLevel {
            font = .systemFont(ofSize: Self.headingSizes[min(max(level, 1), 6) - 1], weight: .semibold)
            paragraph.paragraphSpacingBefore = output.length == 0 ? 0 : 8
        }
        if block.isThematicBreak {
            appendRule(blocks)
            return
        }
        if let identity = block.codeIdentity {
            appendCode(runs, identity: identity, outer: blocks, in: source)
            return
        }
        if let table = block.table, let column = block.column {
            let position = block.row * max(table.columns.count, 1) + column
            fillCells(upTo: position, table: table, outer: blocks)
            openTable = OpenTable(identity: table.identity, columns: table.columns, outer: blocks, next: position + 1)
            blocks.append(cellBlock(table: table, row: block.row, column: column))
            paragraph.paragraphSpacing = 0
            paragraph.alignment =
                switch table.columns.indices.contains(column) ? table.columns[column].alignment : .left {
                case .center: .center
                case .right: .right
                default: .left
                }
            if block.row == 0 { font = .systemFont(ofSize: Self.bodySize, weight: .semibold) }
        }

        var marker: String?
        var taskPrefix = 0
        if let item = block.item {
            let indent = CGFloat(block.listDepth) * Self.listIndent
            paragraph.headIndent = indent
            paragraph.tabStops = [NSTextTab(textAlignment: .left, location: indent)]
            paragraph.paragraphSpacing = 3
            if markedItems.insert(item.identity).inserted {
                paragraph.firstLineHeadIndent = indent - 18
                let text = runs.map { String(source[$0.range].characters) }.joined()
                if text.hasPrefix("[ ] ") {
                    (marker, taskPrefix) = ("☐", 4)
                } else if text.hasPrefix("[x] ") || text.hasPrefix("[X] ") {
                    (marker, taskPrefix) = ("☑", 4)
                } else {
                    marker = item.ordered ? "\(item.ordinal)." : "•"
                }
            } else {
                paragraph.firstLineHeadIndent = indent
            }
        }
        paragraph.textBlocks = blocks

        let start = output.length
        var attributes: [NSAttributedString.Key: Any] = [
            .font: font, .foregroundColor: color, .paragraphStyle: paragraph,
        ]
        if let marker {
            output.append(NSAttributedString(string: marker + "\t", attributes: attributes))
        }
        var skip = taskPrefix
        for run in runs {
            var text = String(source[run.range].characters)
            if skip > 0 {
                let dropped = min(skip, text.count)
                text.removeFirst(dropped)
                skip -= dropped
            }
            guard !text.isEmpty else { continue }
            // HTML вне блоков не разбирается: комментарии скрываются, остальное — текстом.
            if intent == nil, text.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("<!--") { continue }
            if intent == nil { color = .theme(.textSecondary) }
            attributes[.foregroundColor] = color
            appendInline(text, run: run, font: font, attributes: attributes)
        }
        guard output.length > start else { return }
        if block.headerLevel != nil {
            let title = runs.map { String(source[$0.range].characters) }.joined()
            anchors[slugs.slug(for: title)] = start
        }
        output.append(NSAttributedString(string: "\n", attributes: attributes))
    }

    // MARK: - Внутри строки

    private func appendInline(
        _ text: String, run: AttributedString.Runs.Run, font: NSFont, attributes base: [NSAttributedString.Key: Any]
    ) {
        var attributes = base
        let inline = run.inlinePresentationIntent ?? []
        var font = font
        if inline.contains(.code) {
            font = Self.codeFont(size: font.pointSize - 1)
            attributes[.backgroundColor] = NSColor.theme(.panelBackground)
        }
        if inline.contains(.stronglyEmphasized) { font = Self.adding(.bold, to: font) }
        if inline.contains(.emphasized) { font = Self.adding(.italic, to: font) }
        if inline.contains(.strikethrough) { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
        attributes[.font] = font
        if let link = run.link {
            attributes[.link] = link.relativeString
            attributes[.foregroundColor] = NSColor.theme(.accentForeground)
        }
        if let destination = run.imageURL?.relativeString {
            appendImage(destination, alt: text, attributes: attributes)
            return
        }
        // Перевод строки внутри абзаца не начинает новый абзац.
        let breaks = inline.contains(.lineBreak) ? "\u{2028}" : text.replacingOccurrences(of: "\n", with: "\u{2028}")
        output.append(NSAttributedString(string: breaks, attributes: attributes))
    }

    private func appendImage(_ destination: String, alt: String, attributes: [NSAttributedString.Key: Any]) {
        guard let image = images[destination], image.size.width > 0 else {
            var placeholder = attributes
            placeholder[.foregroundColor] = NSColor.theme(.textSecondary)
            output.append(NSAttributedString(string: "[\(alt.isEmpty || alt == "\u{FFFC}" ? destination : alt)]", attributes: placeholder))
            return
        }
        let attachment = NSTextAttachment()
        attachment.image = image
        let scale = min(1, Self.maxImageWidth / image.size.width)
        attachment.bounds = CGRect(x: 0, y: 0, width: image.size.width * scale, height: image.size.height * scale)
        let string = NSMutableAttributedString(attachment: attachment)
        string.addAttributes(attributes, range: NSRange(location: 0, length: string.length))
        output.append(string)
    }

    // MARK: - Особые блоки

    private struct OpenTable {
        let identity: Int
        let columns: [PresentationIntent.TableColumn]
        let outer: [NSTextBlock]
        /// Номер следующей ячейки по строкам.
        var next: Int
    }

    private var endsWithTableCell: Bool {
        guard output.length > 0,
            let style = output.attribute(.paragraphStyle, at: output.length - 1, effectiveRange: nil)
                as? NSParagraphStyle
        else { return false }
        return style.textBlocks.last is NSTextTableBlock
    }

    /// Пустые ячейки от следующей ожидаемой до `position` (не включая).
    private mutating func fillCells(
        upTo position: Int, table: (identity: Int, columns: [PresentationIntent.TableColumn]), outer: [NSTextBlock]
    ) {
        let count = max(table.columns.count, 1)
        var next = openTable?.identity == table.identity ? openTable?.next ?? 0 : 0
        while next < position {
            let paragraph = NSMutableParagraphStyle()
            paragraph.textBlocks = outer + [cellBlock(table: table, row: next / count, column: next % count)]
            output.append(
                NSAttributedString(
                    string: "\n",
                    attributes: [.font: NSFont.systemFont(ofSize: Self.bodySize), .paragraphStyle: paragraph]))
            next += 1
        }
    }

    /// Дополнить последнюю строку таблицы.
    private mutating func closeTable() {
        guard let table = openTable else { return }
        let count = max(table.columns.count, 1)
        let end = (table.next + count - 1) / count * count
        fillCells(upTo: end, table: (table.identity, table.columns), outer: table.outer)
        openTable = nil
    }

    private mutating func appendCode(
        _ runs: [AttributedString.Runs.Run], identity: Int, outer: [NSTextBlock], in source: AttributedString
    ) {
        let block = codeBlocks[identity] ?? Self.boxBlock()
        codeBlocks[identity] = block
        let paragraph = NSMutableParagraphStyle()
        paragraph.textBlocks = outer + [block]
        var text = runs.map { String(source[$0.range].characters) }.joined()
        if text.hasSuffix("\n") { text.removeLast() }
        let attributes: [NSAttributedString.Key: Any] = [
            .font: Self.codeFont(size: Self.bodySize - 1), .foregroundColor: NSColor.theme(.textPrimary),
            .paragraphStyle: paragraph,
        ]
        let start = output.length
        if case .image(let image) = diagrams[identity] {
            appendDiagram(image, outer: outer)
        } else {
            output.append(NSAttributedString(string: text + "\n", attributes: attributes))
            if case .failed(let reason) = diagrams[identity] { appendReason(reason, outer: outer) }
        }
        appendGap(outer)
        if let slot = diagramSlots[identity] {
            output.addAttribute(.diagramSlot, value: slot, range: NSRange(location: start, length: output.length - start))
        }
    }

    private func appendDiagram(_ image: NSImage, outer: [NSTextBlock]) {
        let attachment = NSTextAttachment()
        attachment.attachmentCell = DiagramAttachmentCell(diagram: image)
        let paragraph = NSMutableParagraphStyle()
        paragraph.textBlocks = outer
        let string = NSMutableAttributedString(attachment: attachment)
        string.addAttributes(
            [
                .cursor: NSCursor.pointingHand,
                .toolTip: String(
                    localized: "Click to open the diagram at full size", table: "UIWorkspace",
                    comment: "Markdown preview; diagram tooltip"),
            ], range: NSRange(location: 0, length: string.length))
        string.append(NSAttributedString(string: "\n"))
        string.addAttributes(
            [.font: NSFont.systemFont(ofSize: Self.bodySize), .paragraphStyle: paragraph],
            range: NSRange(location: 0, length: string.length))
        output.append(string)
    }

    private func appendReason(_ reason: String, outer: [NSTextBlock]) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.textBlocks = outer
        paragraph.paragraphSpacingBefore = 4
        output.append(
            NSAttributedString(
                string: reason + "\n",
                attributes: [
                    .font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.theme(.statusWarning),
                    .paragraphStyle: paragraph,
                ]))
    }

    private func appendRule(_ outer: [NSTextBlock]) {
        let block = NSTextBlock()
        block.setContentWidth(100, type: .percentageValueType)
        block.setWidth(1, type: .absoluteValueType, for: .border, edge: .minY)
        block.setBorderColor(.theme(.hoverBackground), for: .minY)
        let paragraph = NSMutableParagraphStyle()
        paragraph.textBlocks = outer + [block]
        output.append(
            NSAttributedString(
                string: "\u{00A0}\n", attributes: [.font: NSFont.systemFont(ofSize: 4), .paragraphStyle: paragraph]))
        appendGap(outer)
    }

    /// Отступ после блока с рамкой: `paragraphSpacing` внутри блока остаётся внутри.
    private func appendGap(_ outer: [NSTextBlock]) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.textBlocks = outer  // внутри цитаты отступ не разрывает её черту
        output.append(
            NSAttributedString(
                string: "\n", attributes: [.font: NSFont.systemFont(ofSize: 6), .paragraphStyle: paragraph]))
    }

    private mutating func quoteBlock(_ identity: Int) -> NSTextBlock {
        if let block = quotes[identity] { return block }
        let block = NSTextBlock()
        block.setContentWidth(100, type: .percentageValueType)
        block.setWidth(3, type: .absoluteValueType, for: .border, edge: .minX)
        block.setBorderColor(.theme(.hoverBackground), for: .minX)
        block.setWidth(10, type: .absoluteValueType, for: .padding, edge: .minX)
        quotes[identity] = block
        return block
    }

    private mutating func cellBlock(
        table: (identity: Int, columns: [PresentationIntent.TableColumn]), row: Int, column: Int
    ) -> NSTextBlock {
        let textTable =
            tables[table.identity]
            ?? {
                let value = NSTextTable()
                value.numberOfColumns = max(table.columns.count, 1)
                value.collapsesBorders = true
                return value
            }()
        tables[table.identity] = textTable
        let cell = NSTextTableBlock(
            table: textTable, startingRow: row, rowSpan: 1, startingColumn: column, columnSpan: 1)
        cell.setWidth(1, type: .absoluteValueType, for: .border)
        cell.setBorderColor(.theme(.hoverBackground))
        cell.setWidth(4, type: .absoluteValueType, for: .padding)
        if row == 0 { cell.backgroundColor = .theme(.panelBackground) }
        return cell
    }

    private static func boxBlock() -> NSTextBlock {
        let block = NSTextBlock()
        block.setContentWidth(100, type: .percentageValueType)
        block.setWidth(8, type: .absoluteValueType, for: .padding)
        block.backgroundColor = .theme(.panelBackground)
        return block
    }

    // MARK: - Шрифты

    private static func codeFont(size: CGFloat) -> NSFont {
        let font = NSFont.editor()
        return NSFont(descriptor: font.fontDescriptor, size: size) ?? font
    }

    private static func adding(_ trait: NSFontDescriptor.SymbolicTraits, to font: NSFont) -> NSFont {
        let descriptor = font.fontDescriptor.withSymbolicTraits(font.fontDescriptor.symbolicTraits.union(trait))
        return NSFont(descriptor: descriptor, size: font.pointSize) ?? font
    }
}
