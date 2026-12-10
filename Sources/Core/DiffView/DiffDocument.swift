/// Строка одной стороны диффа, готовая к показу.
public struct DiffCell: Equatable, Sendable {
    /// Номер строки в своей версии файла.
    public var number: Int
    public var text: String
    /// Строка в исходном `FileDiff` (для выбора строк частичного коммита).
    public var line: DiffLineID
    /// Внутристрочные изменения (UTF-16 диапазоны `text`).
    public var inline: [Range<Int>]

    public init(number: Int, text: String, line: DiffLineID, inline: [Range<Int>] = []) {
        self.number = number
        self.text = text
        self.line = line
        self.inline = inline
    }
}

/// Вид строки или блока изменений.
public enum DiffRowKind: Equatable, Sendable {
    /// Без изменений (контекст).
    case unchanged
    /// Только в новой версии.
    case inserted
    /// Только в старой версии.
    case deleted
    /// Заменено: в блоке есть и удаления, и добавления.
    case modified
    /// Пропущенные между чанками строки (когда дифф прочитан не с полным контекстом).
    case gap
}

/// Строка двухпанельного вида. Стороны выровнены: пустая сторона (`nil`) — заполнитель
/// напротив строки, которой в этой версии нет.
public struct SideBySideRow: Equatable, Sendable {
    public var kind: DiffRowKind
    public var left: DiffCell?
    public var right: DiffCell?
    /// Номер блока изменений в `DiffDocument.blocks`; у неизменённых строк — `nil`.
    public var block: Int?

    public init(kind: DiffRowKind, left: DiffCell?, right: DiffCell?, block: Int?) {
        self.kind = kind
        self.left = left
        self.right = right
        self.block = block
    }
}

/// Строка unified-вида: удалённая, добавленная или контекст, по порядку чанка.
public struct UnifiedRow: Equatable, Sendable {
    public var kind: DiffRowKind
    public var oldNumber: Int?
    public var newNumber: Int?
    public var text: String
    /// `nil` у строки-разделителя пропуска.
    public var line: DiffLineID?
    public var inline: [Range<Int>]
    public var block: Int?

    public init(
        kind: DiffRowKind, oldNumber: Int?, newNumber: Int?, text: String, line: DiffLineID?,
        inline: [Range<Int>] = [], block: Int?
    ) {
        self.kind = kind
        self.oldNumber = oldNumber
        self.newNumber = newNumber
        self.text = text
        self.line = line
        self.inline = inline
        self.block = block
    }
}

/// Блок изменений: непрерывный ряд удалённых/добавленных строк одного чанка. Единица
/// навигации (F7/⇧F7) и выбора для частичного коммита.
public struct ChangeBlock: Equatable, Sendable {
    public var kind: DiffRowKind
    /// Номер чанка в `FileDiff.hunks`.
    public var hunk: Int
    /// Строки-изменения блока в исходном диффе.
    public var lines: [DiffLineID]
    /// Строки блока в `DiffDocument.sideBySide`.
    public var sideBySideRows: Range<Int>
    /// Строки блока в `DiffDocument.unified`.
    public var unifiedRows: Range<Int>

    public init(
        kind: DiffRowKind, hunk: Int, lines: [DiffLineID], sideBySideRows: Range<Int>,
        unifiedRows: Range<Int>
    ) {
        self.kind = kind
        self.hunk = hunk
        self.lines = lines
        self.sideBySideRows = sideBySideRows
        self.unifiedRows = unifiedRows
    }
}

/// Режим показа диффа.
public enum DiffLayout: Equatable, Sendable, CaseIterable {
    case sideBySide
    case unified
}

/// Дифф одного файла, подготовленный к показу в двух видах: выровненные строки,
/// внутристрочные изменения и блоки изменений. Строится один раз вне главного потока.
public struct DiffDocument: Equatable, Sendable {
    /// Контекст для чтения диффа целиком: вьюер показывает весь файл, а не только окрестности.
    public static let fullFileContext = 1_000_000

    public var diff: FileDiff
    public var sideBySide: [SideBySideRow]
    public var unified: [UnifiedRow]
    public var blocks: [ChangeBlock]

    public init(diff: FileDiff) {
        self.diff = diff
        var builder = Builder()
        if !diff.isBinary {
            builder.build(diff)
        }
        sideBySide = builder.sideBySide
        unified = builder.unified
        blocks = builder.blocks
    }

    /// Путь файла для заголовка.
    public var path: RepoPath { diff.path }

    /// Частичный выбор поддерживается правилом `PatchBuilder`: изменённый текстовый файл без
    /// смены режима. Остальные индексируются только целиком.
    public var supportsPartialSelection: Bool {
        diff.change == .modified && !diff.isBinary && diff.oldMode == diff.newMode
            && diff.oldPath != nil && diff.newPath != nil
    }

    /// Строки блока в выбранном виде.
    public func rows(of block: Int, in layout: DiffLayout) -> Range<Int> {
        switch layout {
        case .sideBySide: blocks[block].sideBySideRows
        case .unified: blocks[block].unifiedRows
        }
    }

    /// Число строк в выбранном виде.
    public func rowCount(in layout: DiffLayout) -> Int {
        switch layout {
        case .sideBySide: sideBySide.count
        case .unified: unified.count
        }
    }

    // MARK: Построение

    private struct Builder {
        var sideBySide: [SideBySideRow] = []
        var unified: [UnifiedRow] = []
        var blocks: [ChangeBlock] = []

        mutating func build(_ diff: FileDiff) {
            var previousEnd: (old: Int, new: Int)?
            for (hunkIndex, hunk) in diff.hunks.enumerated() {
                let firstOld = hunk.oldCount == 0 ? hunk.oldStart + 1 : hunk.oldStart
                let firstNew = hunk.newCount == 0 ? hunk.newStart + 1 : hunk.newStart
                let skippedBefore = previousEnd.map { firstOld > $0.old + 1 || firstNew > $0.new + 1 }
                    ?? (firstOld > 1 || firstNew > 1)
                if skippedBefore {
                    appendGap()
                }
                var oldNumber = firstOld
                var newNumber = firstNew
                var index = 0
                let lines = hunk.lines
                while index < lines.count {
                    let line = lines[index]
                    if line.kind == .context {
                        let id = DiffLineID(hunk: hunkIndex, line: index)
                        let text = line.text
                        sideBySide.append(SideBySideRow(
                            kind: .unchanged,
                            left: DiffCell(number: oldNumber, text: text, line: id),
                            right: DiffCell(number: newNumber, text: text, line: id), block: nil))
                        unified.append(UnifiedRow(
                            kind: .unchanged, oldNumber: oldNumber, newNumber: newNumber, text: text, line: id,
                            block: nil))
                        oldNumber += 1
                        newNumber += 1
                        index += 1
                        continue
                    }
                    var removed: [Int] = []
                    var added: [Int] = []
                    while index < lines.count, lines[index].kind != .context {
                        if lines[index].kind == .removed { removed.append(index) } else { added.append(index) }
                        index += 1
                    }
                    appendBlock(
                        hunkIndex: hunkIndex, hunk: hunk, removed: removed, added: added,
                        oldNumber: &oldNumber, newNumber: &newNumber)
                }
                previousEnd = (oldNumber - 1, newNumber - 1)
            }
        }

        private mutating func appendGap() {
            sideBySide.append(SideBySideRow(kind: .gap, left: nil, right: nil, block: nil))
            unified.append(UnifiedRow(kind: .gap, oldNumber: nil, newNumber: nil, text: "", line: nil, block: nil))
        }

        private mutating func appendBlock(
            hunkIndex: Int, hunk: DiffHunk, removed: [Int], added: [Int], oldNumber: inout Int,
            newNumber: inout Int
        ) {
            let kind: DiffRowKind = removed.isEmpty ? .inserted : added.isEmpty ? .deleted : .modified
            let blockIndex = blocks.count
            let oldTexts = removed.map { hunk.lines[$0].text }
            let newTexts = added.map { hunk.lines[$0].text }
            // Пары по порядку: i-я удалённая напротив i-й добавленной.
            var oldInline = [[Range<Int>]](repeating: [], count: removed.count)
            var newInline = [[Range<Int>]](repeating: [], count: added.count)
            for pair in 0..<min(removed.count, added.count) {
                let changes = InlineDiff.changes(old: oldTexts[pair], new: newTexts[pair])
                oldInline[pair] = changes.old
                newInline[pair] = changes.new
            }

            let firstSideBySide = sideBySide.count
            for row in 0..<max(removed.count, added.count) {
                var left: DiffCell?
                var right: DiffCell?
                if row < removed.count {
                    left = DiffCell(
                        number: oldNumber + row, text: oldTexts[row],
                        line: DiffLineID(hunk: hunkIndex, line: removed[row]), inline: oldInline[row])
                }
                if row < added.count {
                    right = DiffCell(
                        number: newNumber + row, text: newTexts[row],
                        line: DiffLineID(hunk: hunkIndex, line: added[row]), inline: newInline[row])
                }
                sideBySide.append(SideBySideRow(kind: kind, left: left, right: right, block: blockIndex))
            }

            // Unified: строки в порядке чанка (git выводит удаления перед добавлениями).
            let firstUnified = unified.count
            var removedSeen = 0
            var addedSeen = 0
            for lineIndex in (removed + added).sorted() {
                let id = DiffLineID(hunk: hunkIndex, line: lineIndex)
                if hunk.lines[lineIndex].kind == .removed {
                    unified.append(UnifiedRow(
                        kind: kind, oldNumber: oldNumber + removedSeen, newNumber: nil,
                        text: oldTexts[removedSeen], line: id, inline: oldInline[removedSeen], block: blockIndex))
                    removedSeen += 1
                } else {
                    unified.append(UnifiedRow(
                        kind: kind, oldNumber: nil, newNumber: newNumber + addedSeen,
                        text: newTexts[addedSeen], line: id, inline: newInline[addedSeen], block: blockIndex))
                    addedSeen += 1
                }
            }

            blocks.append(ChangeBlock(
                kind: kind, hunk: hunkIndex,
                lines: (removed + added).sorted().map { DiffLineID(hunk: hunkIndex, line: $0) },
                sideBySideRows: firstSideBySide..<sideBySide.count, unifiedRows: firstUnified..<unified.count))
            oldNumber += removed.count
            newNumber += added.count
        }
    }
}
