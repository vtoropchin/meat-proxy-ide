import Testing
@testable import Core

struct RecentProjectsSelectionTests {
    private let a = ProjectLocation(path: "/p/a")
    private let b = ProjectLocation(path: "/p/b")
    private let c = ProjectLocation(path: "/p/c")

    @Test func selectedMiddleRowMovesToNext() {
        #expect(RecentProjectsSelection.after(removing: b, from: [a, b, c], selection: b) == c)
    }

    @Test func selectedFirstRowMovesToNext() {
        #expect(RecentProjectsSelection.after(removing: a, from: [a, b, c], selection: a) == b)
    }

    @Test func selectedLastRowMovesToPrevious() {
        #expect(RecentProjectsSelection.after(removing: c, from: [a, b, c], selection: c) == b)
    }

    @Test func onlyRowLeavesNoSelection() {
        #expect(RecentProjectsSelection.after(removing: a, from: [a], selection: a) == nil)
    }

    @Test func removingAnotherRowKeepsSelection() {
        #expect(RecentProjectsSelection.after(removing: a, from: [a, b, c], selection: c) == c)
        #expect(RecentProjectsSelection.after(removing: a, from: [a, b, c], selection: nil) == nil)
    }

    @Test func selectedRowMissingFromListLeavesNoSelection() {
        #expect(RecentProjectsSelection.after(removing: c, from: [a, b], selection: c) == nil)
    }
}
