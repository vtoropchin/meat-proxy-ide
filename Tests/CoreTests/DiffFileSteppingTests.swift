import Testing
@testable import Core

@Suite struct DiffFileSteppingTests {
    /// Три блока: замена, удаление, добавление.
    private let diff = FileDiff(
        oldPath: "f.txt", newPath: "f.txt", change: .modified, oldMode: "100644", newMode: "100644",
        hunks: [
            DiffHunk(oldStart: 1, oldCount: 5, newStart: 1, newCount: 5, lines: [
                DiffLine(.context, "a"), DiffLine(.removed, "b"), DiffLine(.added, "B"), DiffLine(.context, "c"),
                DiffLine(.removed, "d"), DiffLine(.context, "e"), DiffLine(.added, "f"),
            ]),
        ])

    private func step(
        _ direction: DiffStepDirection, current: Int?, document: DiffDocument?, neighbor: Bool,
        armed: DiffStepDirection? = nil
    ) -> DiffStepOutcome {
        DiffFileStepping.step(
            direction, current: current, row: 0, in: document, layout: .sideBySide, hasNeighbor: neighbor,
            armed: armed)
    }

    @Test func insideTheFileMovesBetweenBlocks() {
        let document = DiffDocument(diff: diff)
        #expect(step(.forward, current: 0, document: document, neighbor: true) == .moveToBlock(1))
        #expect(step(.backward, current: 2, document: document, neighbor: true) == .moveToBlock(1))
    }

    @Test func firstPressAtTheLastChangeArmsAndSecondOpensTheNextFile() {
        let document = DiffDocument(diff: diff)
        #expect(step(.forward, current: 2, document: document, neighbor: true) == .arm(.forward))
        #expect(step(.forward, current: 2, document: document, neighbor: true, armed: .forward)
            == .openNeighbor(.forward))
    }

    @Test func backwardIsSymmetric() {
        let document = DiffDocument(diff: diff)
        #expect(step(.backward, current: 0, document: document, neighbor: true) == .arm(.backward))
        #expect(step(.backward, current: 0, document: document, neighbor: true, armed: .backward)
            == .openNeighbor(.backward))
    }

    @Test func armedInTheOtherDirectionOnlyArmsAgain() {
        let document = DiffDocument(diff: diff)
        #expect(step(.forward, current: 2, document: document, neighbor: true, armed: .backward) == .arm(.forward))
    }

    @Test func edgeOfTheListIsReportedWithoutWrapping() {
        let document = DiffDocument(diff: diff)
        #expect(step(.forward, current: 2, document: document, neighbor: false) == .atEdge(.forward))
        #expect(step(.backward, current: 0, document: document, neighbor: false, armed: .backward)
            == .atEdge(.backward))
    }

    @Test func fileWithoutBlocksOpensTheNeighborAtOnce() {
        let binary = DiffDocument(diff: FileDiff(oldPath: "b.bin", newPath: "b.bin", change: .modified, isBinary: true))
        #expect(step(.forward, current: nil, document: binary, neighbor: true) == .openNeighbor(.forward))
        #expect(step(.backward, current: nil, document: nil, neighbor: true) == .openNeighbor(.backward))
        #expect(step(.forward, current: nil, document: nil, neighbor: false) == .atEdge(.forward))
    }

    @Test func entryBlockIsFirstForwardAndLastBackward() {
        #expect(DiffFileStepping.entryBlock(for: .forward, blockCount: 3) == 0)
        #expect(DiffFileStepping.entryBlock(for: .backward, blockCount: 3) == 2)
        #expect(DiffFileStepping.entryBlock(for: .forward, blockCount: 0) == nil)
    }

    @Test func texts() {
        #expect(DiffFileStepping.hint(for: .forward, neighborName: "b.swift") == "Press F7 again to go to b.swift")
        #expect(DiffFileStepping.hint(for: .backward, neighborName: "a.swift") == "Press ⇧F7 again to go to a.swift")
        #expect(DiffFileStepping.edgeMessage(for: .forward) == "Last change in the last file")
        #expect(DiffFileStepping.edgeMessage(for: .backward) == "First change in the first file")
    }
}
