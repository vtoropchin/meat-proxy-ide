import Testing
@testable import Core

@Suite struct DiffSourceJumpTests {
    /// Старый: a b c d e. Новый: a B c e f.
    /// Side-by-side: a | b→B | c | d→∅ | e | ∅→f. Unified: a, -b, +B, c, -d, e, +f.
    private let document = DiffDocument(diff: FileDiff(
        oldPath: "f.txt", newPath: "f.txt", change: .modified, oldMode: "100644", newMode: "100644",
        hunks: [
            DiffHunk(oldStart: 1, oldCount: 5, newStart: 1, newCount: 5, lines: [
                DiffLine(.context, "a"), DiffLine(.removed, "b"), DiffLine(.added, "B"), DiffLine(.context, "c"),
                DiffLine(.removed, "d"), DiffLine(.context, "e"), DiffLine(.added, "f"),
            ]),
        ]))

    @Test func sideBySideRowsMapToNewSideNumbers() {
        let lines = (0..<6).map { DiffSourceJump.line(forRow: $0, in: document, layout: .sideBySide) }
        // Строка 3 — удаление d: следующая строка новой стороны — «e» (4).
        #expect(lines == [1, 2, 3, 4, 4, 5])
    }

    @Test func unifiedRowsMapToNewSideNumbers() {
        let lines = (0..<7).map { DiffSourceJump.line(forRow: $0, in: document, layout: .unified) }
        // -b → следующая «+B» (2); -d → следующая «e» (4).
        #expect(lines == [1, 2, 2, 3, 4, 4, 5])
    }

    @Test func deletionAtEndOfFileMapsToPreviousLine() {
        let diff = FileDiff(
            oldPath: "f", newPath: "f", change: .modified,
            hunks: [DiffHunk(oldStart: 1, oldCount: 3, newStart: 1, newCount: 2, lines: [
                DiffLine(.context, "a"), DiffLine(.context, "b"), DiffLine(.removed, "c"),
            ])])
        let document = DiffDocument(diff: diff)
        #expect(DiffSourceJump.line(forRow: 2, in: document, layout: .sideBySide) == 2)
        #expect(DiffSourceJump.line(forRow: 2, in: document, layout: .unified) == 2)
    }

    @Test func gapRowTakesNextNumberedRow() {
        let diff = FileDiff(
            oldPath: "f", newPath: "f", change: .modified,
            hunks: [DiffHunk(oldStart: 10, oldCount: 1, newStart: 10, newCount: 1, lines: [
                DiffLine(.removed, "x"), DiffLine(.added, "y"),
            ])])
        let document = DiffDocument(diff: diff)
        #expect(document.sideBySide.first?.kind == .gap)
        #expect(DiffSourceJump.line(forRow: 0, in: document, layout: .sideBySide) == 10)
    }

    @Test func fullyDeletedFileFallsBackToFirstLine() {
        let diff = FileDiff(
            oldPath: "f", newPath: nil, change: .deleted,
            hunks: [DiffHunk(oldStart: 1, oldCount: 2, newStart: 0, newCount: 0, lines: [
                DiffLine(.removed, "a"), DiffLine(.removed, "b"),
            ])])
        let document = DiffDocument(diff: diff)
        #expect(DiffSourceJump.line(forRow: 1, in: document, layout: .unified) == 1)
    }

    @Test func emptyDocumentAndOutOfRangeRowsAreSafe() {
        let empty = DiffDocument(diff: FileDiff(oldPath: "f", newPath: "f", change: .modified, isBinary: true))
        #expect(DiffSourceJump.line(forRow: 5, in: empty, layout: .sideBySide) == 1)
        #expect(DiffSourceJump.anchorRow(clickedRow: 3, currentChange: nil, topVisibleRow: 0, in: empty, layout: .unified) == 0)
        #expect(DiffSourceJump.line(forRow: -3, in: document, layout: .sideBySide) == 1)
        #expect(DiffSourceJump.line(forRow: 99, in: document, layout: .sideBySide) == 5)
    }

    @Test func anchorPrefersClickThenCurrentChangeThenTopRow() {
        func anchor(_ click: Int?, _ change: Int?, _ top: Int, _ layout: DiffLayout = .sideBySide) -> Int {
            DiffSourceJump.anchorRow(
                clickedRow: click, currentChange: change, topVisibleRow: top, in: document, layout: layout)
        }
        #expect(anchor(2, 1, 0) == 2)
        #expect(anchor(nil, 1, 0) == 3)
        #expect(anchor(nil, 2, 0, .unified) == 6)
        #expect(anchor(nil, nil, 4) == 4)
        #expect(anchor(100, nil, 0) == 5)
        #expect(anchor(nil, 9, 2) == 2)
    }
}
