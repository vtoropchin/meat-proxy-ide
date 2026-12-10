import Core

/// Строка одной панели вьюера, уже переведённая в то, что рисуется: номера, текст, фон.
/// Строится из `DiffDocument` один раз при показе; отрисовка берёт только видимые строки.
struct DiffPaneLine: Equatable {
    enum Background: Equatable {
        case none
        case inserted
        case deleted
        case modified
        /// Заполнитель напротив строки другой стороны: цвет блока, приглушённый.
        case filler(DiffRowKind)
        case gap
    }

    /// Номера строк: одна колонка в двухпанельном виде, две (старый, новый) — в unified.
    var numbers: [Int?]
    var text: String
    var inline: [Range<Int>]
    /// Внутристрочные изменения — удаления (старая сторона) или добавления (новая).
    var inlineIsDeletion: Bool
    var background: Background
    var block: Int?
    /// Подсветка синтаксиса строки (UTF-16 диапазоны `text`).
    var syntax: [SyntaxSpan] = []

    static func sideBySide(
        _ document: DiffDocument, syntax: DiffSyntaxHighlights = .none
    ) -> (left: [DiffPaneLine], right: [DiffPaneLine]) {
        var left: [DiffPaneLine] = []
        var right: [DiffPaneLine] = []
        left.reserveCapacity(document.sideBySide.count)
        right.reserveCapacity(document.sideBySide.count)
        for row in document.sideBySide {
            left.append(line(row.left, kind: row.kind, block: row.block, deletion: true, syntax: syntax))
            right.append(line(row.right, kind: row.kind, block: row.block, deletion: false, syntax: syntax))
        }
        return (left, right)
    }

    static func unified(_ document: DiffDocument, syntax: DiffSyntaxHighlights = .none) -> [DiffPaneLine] {
        document.unified.map { row in
            let background: Background
            switch row.kind {
            case .unchanged: background = .none
            case .gap: background = .gap
            case .inserted, .deleted, .modified:
                // В unified-виде удалённая строка всегда «удалена», добавленная — «добавлена».
                background = row.newNumber == nil ? .deleted : .inserted
            }
            // Удалённая строка — из старой версии, остальные — из новой.
            let spans = row.newNumber == nil
                ? syntax.spans(line: row.oldNumber, old: true) : syntax.spans(line: row.newNumber, old: false)
            return DiffPaneLine(
                numbers: [row.oldNumber, row.newNumber], text: row.text, inline: row.inline,
                inlineIsDeletion: row.newNumber == nil, background: background, block: row.block, syntax: spans)
        }
    }

    private static func line(
        _ cell: DiffCell?, kind: DiffRowKind, block: Int?, deletion: Bool, syntax: DiffSyntaxHighlights
    ) -> DiffPaneLine {
        let background: Background
        switch (kind, cell) {
        case (.gap, _): background = .gap
        case (.unchanged, _): background = .none
        case (_, nil): background = .filler(kind)
        case (.inserted, _): background = .inserted
        case (.deleted, _): background = .deleted
        case (.modified, _): background = .modified
        }
        return DiffPaneLine(
            numbers: [cell?.number], text: cell?.text ?? "", inline: cell?.inline ?? [],
            inlineIsDeletion: deletion, background: background, block: block,
            syntax: syntax.spans(line: cell?.number, old: deletion))
    }
}
