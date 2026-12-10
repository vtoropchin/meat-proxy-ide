/// Подсветка синтаксиса обеих версий файла в диффе: участки по номерам строк, смещения —
/// в UTF-16 внутри текста строки (как `DiffCell.text`).
public struct DiffSyntaxHighlights: Equatable, Sendable {
    /// Номер строки старой версии → участки.
    public var old: [Int: [SyntaxSpan]]
    /// Номер строки новой версии → участки.
    public var new: [Int: [SyntaxSpan]]

    public init(old: [Int: [SyntaxSpan]] = [:], new: [Int: [SyntaxSpan]] = [:]) {
        self.old = old
        self.new = new
    }

    public static let none = DiffSyntaxHighlights()

    /// Участки строки: `old` — сторона старой версии.
    public func spans(line number: Int?, old isOld: Bool) -> [SyntaxSpan] {
        guard let number else { return [] }
        return (isOld ? old[number] : new[number]) ?? []
    }
}

/// Сценарий подсветки диффа: собрать текст каждой стороны из строк документа (полный
/// контекст даёт весь файл), раскрасить через порт `SyntaxHighlighting`, разложить по строкам.
public enum DiffSyntax {
    @concurrent
    public static func highlight(_ document: DiffDocument, using highlighter: any SyntaxHighlighting) async
        -> DiffSyntaxHighlights
    {
        guard !document.diff.isBinary else { return .none }
        let old = SideText(document.sideBySide.compactMap(\.left))
        let new = SideText(document.sideBySide.compactMap(\.right))
        let oldPath = document.diff.oldPath ?? document.path
        let newPath = document.diff.newPath ?? document.path
        var result = DiffSyntaxHighlights()
        if !old.lines.isEmpty {
            result.old = old.split(await highlighter.highlight(old.text, path: oldPath))
        }
        if Task.isCancelled { return .none }
        if !new.lines.isEmpty {
            result.new = new.split(await highlighter.highlight(new.text, path: newPath))
        }
        return result
    }

    /// Текст одной стороны: строки по порядку через `\n`, с началом каждой строки.
    struct SideText {
        struct Line: Equatable {
            var number: Int
            /// Смещение начала строки в `text` (UTF-16).
            var start: Int
            var length: Int
        }

        var text: String
        var lines: [Line]

        init(_ cells: [DiffCell]) {
            var lines: [Line] = []
            lines.reserveCapacity(cells.count)
            var offset = 0
            for cell in cells {
                let length = cell.text.utf16.count
                lines.append(Line(number: cell.number, start: offset, length: length))
                offset += length + 1
            }
            self.lines = lines
            text = cells.map(\.text).joined(separator: "\n")
        }

        /// Участки текста стороны → участки строк в координатах строки. Участок через несколько
        /// строк (многострочный комментарий) делится по строкам.
        func split(_ spans: [SyntaxSpan]) -> [Int: [SyntaxSpan]] {
            var result: [Int: [SyntaxSpan]] = [:]
            var lineIndex = 0
            for span in spans.sorted(by: { $0.range.lowerBound < $1.range.lowerBound }) {
                // Строки целиком до начала участка больше не понадобятся: участки отсортированы.
                while lineIndex < lines.count, lines[lineIndex].start + lines[lineIndex].length <= span.range.lowerBound {
                    lineIndex += 1
                }
                var index = lineIndex
                while index < lines.count, lines[index].start < span.range.upperBound {
                    let line = lines[index]
                    let lower = max(span.range.lowerBound, line.start) - line.start
                    let upper = min(span.range.upperBound, line.start + line.length) - line.start
                    if lower < upper {
                        result[line.number, default: []].append(SyntaxSpan(range: lower..<upper, kind: span.kind))
                    }
                    index += 1
                }
            }
            return result
        }
    }
}
