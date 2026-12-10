import Testing
@testable import Core

@Suite struct DiffDocumentTests {
    /// Старый: a b c d e. Новый: a B c e f.
    /// Блок 0 — замена b→B (modified), блок 1 — удаление d (deleted), блок 2 — добавление f (inserted).
    private let diff = FileDiff(
        oldPath: "f.txt", newPath: "f.txt", change: .modified, oldMode: "100644", newMode: "100644",
        hunks: [
            DiffHunk(oldStart: 1, oldCount: 5, newStart: 1, newCount: 5, lines: [
                DiffLine(.context, "a"), DiffLine(.removed, "b"), DiffLine(.added, "B"), DiffLine(.context, "c"),
                DiffLine(.removed, "d"), DiffLine(.context, "e"), DiffLine(.added, "f"),
            ]),
        ])

    @Test func sideBySideAlignsBlocksWithFillers() {
        let document = DiffDocument(diff: diff)
        let rows = document.sideBySide
        #expect(rows.map(\.kind) == [.unchanged, .modified, .unchanged, .deleted, .unchanged, .inserted])
        #expect(rows.map { $0.left?.number } == [1, 2, 3, 4, 5, nil])
        #expect(rows.map { $0.right?.number } == [1, 2, 3, nil, 4, 5])
        #expect(rows.map { $0.left?.text } == ["a", "b", "c", "d", "e", nil])
        #expect(rows.map { $0.right?.text } == ["a", "B", "c", nil, "e", "f"])
        #expect(rows.map(\.block) == [nil, 0, nil, 1, nil, 2])
    }

    @Test func blocksCarryLineIDsAndRowRangesForBothLayouts() {
        let document = DiffDocument(diff: diff)
        #expect(document.blocks.map(\.kind) == [.modified, .deleted, .inserted])
        #expect(document.blocks[0].lines == [DiffLineID(hunk: 0, line: 1), DiffLineID(hunk: 0, line: 2)])
        #expect(document.blocks.map(\.sideBySideRows) == [1..<2, 3..<4, 5..<6])
        // Unified: a, -b, +B, c, -d, e, +f.
        #expect(document.blocks.map(\.unifiedRows) == [1..<3, 4..<5, 6..<7])
        #expect(document.unified.map { $0.oldNumber } == [1, 2, nil, 3, 4, 5, nil])
        #expect(document.unified.map { $0.newNumber } == [1, nil, 2, 3, nil, 4, 5])
    }

    @Test func unevenBlockPairsInOrderAndFillsTheShorterSide() {
        let diff = FileDiff(
            oldPath: "f", newPath: "f", change: .modified,
            hunks: [DiffHunk(oldStart: 10, oldCount: 1, newStart: 10, newCount: 3, lines: [
                DiffLine(.removed, "let x = 1"), DiffLine(.added, "let x = 2"), DiffLine(.added, "y"),
                DiffLine(.added, "z"),
            ])])
        let document = DiffDocument(diff: diff)
        #expect(document.sideBySide.first?.kind == .gap)
        let rows = document.sideBySide.dropFirst()
        #expect(rows.map { $0.left?.number } == [10, nil, nil])
        #expect(rows.map { $0.right?.number } == [10, 11, 12])
        #expect(rows.allSatisfy { $0.kind == .modified && $0.block == 0 })
        // Внутристрочная подсветка — только у пары.
        #expect(rows.first?.left?.inline == [8..<9])
        #expect(rows.first?.right?.inline == [8..<9])
        #expect(rows.last?.right?.inline == [])
    }

    @Test func gapsAppearBetweenDistantHunks() {
        let diff = FileDiff(
            oldPath: "f", newPath: "f", change: .modified,
            hunks: [
                DiffHunk(oldStart: 1, oldCount: 1, newStart: 1, newCount: 1, lines: [
                    DiffLine(.removed, "a"), DiffLine(.added, "A"),
                ]),
                DiffHunk(oldStart: 20, oldCount: 1, newStart: 20, newCount: 1, lines: [
                    DiffLine(.removed, "t"), DiffLine(.added, "T"),
                ]),
            ])
        let document = DiffDocument(diff: diff)
        #expect(document.sideBySide.map(\.kind) == [.modified, .gap, .modified])
        #expect(document.unified.map(\.kind) == [.modified, .modified, .gap, .modified, .modified])
        #expect(document.blocks.map(\.hunk) == [0, 1])
    }

    @Test func addedFileIsOneInsertedBlockWithoutPartialSelection() {
        let diff = FileDiff(
            oldPath: nil, newPath: "new.txt", change: .added,
            hunks: [DiffHunk(oldStart: 0, oldCount: 0, newStart: 1, newCount: 2, lines: [
                DiffLine(.added, "x"), DiffLine(.added, "y"),
            ])])
        let document = DiffDocument(diff: diff)
        #expect(document.sideBySide.map(\.kind) == [.inserted, .inserted])
        #expect(document.sideBySide.map { $0.right?.number } == [1, 2])
        #expect(document.blocks.count == 1)
        #expect(!document.supportsPartialSelection)
    }

    @Test func binaryFileHasNoRows() {
        let document = DiffDocument(diff: FileDiff(oldPath: "i.png", newPath: "i.png", change: .modified, isBinary: true))
        #expect(document.sideBySide.isEmpty && document.unified.isEmpty && document.blocks.isEmpty)
        #expect(!document.supportsPartialSelection)
    }

    @Test func navigationMovesBetweenBlocksAndStopsAtEnds() {
        let document = DiffDocument(diff: diff)
        #expect(DiffNavigation.next(after: nil, row: 0, in: document, layout: .sideBySide) == 0)
        #expect(DiffNavigation.next(after: nil, row: 2, in: document, layout: .sideBySide) == 1)
        #expect(DiffNavigation.next(after: 0, row: 0, in: document, layout: .sideBySide) == 1)
        #expect(DiffNavigation.next(after: 2, row: 0, in: document, layout: .sideBySide) == nil)
        #expect(DiffNavigation.previous(before: 2, row: 0, in: document, layout: .sideBySide) == 1)
        #expect(DiffNavigation.previous(before: 0, row: 0, in: document, layout: .sideBySide) == nil)
        #expect(DiffNavigation.previous(before: nil, row: 5, in: document, layout: .unified) == 1)
        #expect(DiffNavigation.next(after: nil, row: 5, in: document, layout: .unified) == 2)
    }

    @Test func blockCheckboxSelectsAllLinesAndProducesPatch() throws {
        let document = DiffDocument(diff: diff)
        var selection = DiffSelection()
        #expect(selection.state(of: 0, in: document) == .off)
        selection.toggle(block: 2, in: document)
        #expect(selection.state(of: 2, in: document) == .on)
        let patch = try #require(try selection.indexPatch(for: document))
        #expect(!patch.reverse)
        // Изменения блоков 0 и 1 не выбраны: b остаётся контекстом, B выброшено, d остаётся контекстом.
        #expect(patch.text.hasSuffix("""
            @@ -1,5 +1,6 @@
             a
             b
             c
             d
             e
            +f

            """))
        selection.toggle(block: 2, in: document)
        #expect(selection.isEmpty)
        #expect(try selection.indexPatch(for: document) == nil)
    }

    @Test func partialLineSelectionShowsMixedAndToggleCompletesIt() {
        let document = DiffDocument(diff: diff)
        var selection = DiffSelection(lines: [DiffLineID(hunk: 0, line: 2)])
        #expect(selection.state(of: 0, in: document) == .mixed)
        selection.toggle(block: 0, in: document)
        #expect(selection.state(of: 0, in: document) == .on)
        #expect(DiffSelection.all(in: document).lines.count == 4)
    }
}

@Suite struct InlineDiffTests {
    @Test func marksChangedWordsOnBothSides() {
        let changes = InlineDiff.changes(old: "let value = compute(a, b)", new: "let total = compute(a, c)")
        #expect(changes.old == [4..<9, 23..<24])
        #expect(changes.new == [4..<9, 23..<24])
    }

    @Test func insertionOnlyMarksNewSide() {
        let changes = InlineDiff.changes(old: "foo(a)", new: "foo(a, b)")
        #expect(changes.old == [])
        #expect(changes.new == [5..<8])
    }

    @Test func completelyDifferentLinesHaveNoInlineMarks() {
        #expect(InlineDiff.changes(old: "alpha beta", new: "gamma delta") == .none)
    }

    @Test func rangesAreInUTF16Units() {
        // «ё» — одна единица UTF-16, эмодзи — две.
        let changes = InlineDiff.changes(old: "ёж 😀 x", new: "ёж 😀 y")
        #expect(changes.old == [6..<7])
        #expect(changes.new == [6..<7])
    }

    /// Длинные строки с множеством правок не разбираются: подсветка только фоном,
    /// без квадратичной памяти на строку.
    @Test func manyEditsFallBackToWholeLine() {
        let old = (0..<1_500).map { String($0 * 7 % 1000) }.joined(separator: ", ")
        let new = (0..<1_500).map { String($0 * 13 % 1000) }.joined(separator: ", ")
        let clock = ContinuousClock()
        var changes = InlineChanges.none
        let elapsed = clock.measure { changes = InlineDiff.changes(old: old, new: new) }
        #expect(changes == .none)
        #expect(elapsed < .milliseconds(200))
    }

    @Test func myersFindsLongestCommonSubsequence() {
        let a = Array("ABCABBA")
        let b = Array("CBABAC")
        let pairs = InlineDiff.commonPairs(a, b) ?? []
        #expect(pairs.count == 4)
        #expect(pairs.allSatisfy { a[$0.old] == b[$0.new] })
        #expect(zip(pairs, pairs.dropFirst()).allSatisfy { $0.old < $1.old && $0.new < $1.new })
        #expect(InlineDiff.commonPairs(a, b, maxEdits: 2) == nil)
    }

    @Test func identicalLinesHaveNoChanges() {
        #expect(InlineDiff.changes(old: "same line", new: "same line") == InlineChanges(old: [], new: []))
    }
}
