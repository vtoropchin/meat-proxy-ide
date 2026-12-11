import Testing
@testable import Core

private func ref(_ name: String, head: Bool = false) -> Ref {
    let kind: Ref.Kind = name.hasPrefix("refs/heads/") ? .localBranch : .remoteBranch
    return Ref(fullName: name, kind: kind, target: ObjectID("aaa"), isHead: head)
}

private let refs = [
    ref("refs/heads/alpha"), ref("refs/heads/main", head: true), ref("refs/heads/zeta"),
    ref("refs/remotes/origin/main"), ref("refs/remotes/origin/HEAD"),
]

/// Выбор строки попапа веток: начальный, стрелки по кругу, сохранение при фильтре.
@Suite struct BranchSelectionTests {
    @Test func startsOnCurrentBranch() {
        let list = BranchList(refs: refs)
        #expect(BranchSelection(in: list).selected(in: list)?.name == "main")
        #expect(list.entries.map(\.name) == ["main", "alpha", "zeta", "origin/main"])
    }

    @Test func startsOnFirstWithoutCurrentAndIsEmptyForEmptyList() {
        let list = BranchList(refs: refs, filter: "a")
        #expect(BranchSelection(in: list).selected(in: list)?.name == "main")
        let filtered = BranchList(refs: refs, filter: "zet")
        #expect(BranchSelection(in: filtered).selected(in: filtered)?.name == "zeta")
        let empty = BranchList(refs: refs, filter: "nothing")
        #expect(BranchSelection(in: empty).selectedID == nil)
    }

    @Test func arrowsMoveAcrossSectionsAndWrap() {
        let list = BranchList(refs: refs)
        var selection = BranchSelection(in: list)
        selection.move(by: 1, in: list)
        #expect(selection.selected(in: list)?.name == "alpha")
        selection.move(by: 2, in: list)
        #expect(selection.selected(in: list)?.name == "origin/main")
        selection.move(by: 1, in: list)
        #expect(selection.selected(in: list)?.name == "main")
        selection.move(by: -1, in: list)
        #expect(selection.selected(in: list)?.name == "origin/main")
    }

    @Test func moveWithoutVisibleSelectionStartsAtEdge() {
        let full = BranchList(refs: refs)
        var selection = BranchSelection(in: full)
        let other = BranchList(refs: refs, filter: "zeta")
        let hidden = BranchList(refs: refs, filter: "alpha")
        selection.move(by: -1, in: other)  // main не видна: вверх — к последней
        #expect(selection.selected(in: other)?.name == "zeta")
        selection.move(by: 1, in: hidden)
        #expect(selection.selected(in: hidden)?.name == "alpha")
        selection.move(by: 1, in: BranchList(refs: refs, filter: "nothing"))
        #expect(selection.selectedID == nil)
    }

    @Test func reconcileKeepsVisibleSelectionOtherwisePrefersCurrent() {
        let full = BranchList(refs: refs)
        var selection = BranchSelection(in: full)
        selection.select(full.local[2])  // zeta
        selection.reconcile(with: BranchList(refs: refs, filter: "z"))
        #expect(selection.selected(in: full)?.name == "zeta")
        selection.reconcile(with: BranchList(refs: refs, filter: "ma"))
        #expect(selection.selected(in: full)?.name == "main")
        selection.select(full.local[1])  // alpha
        let remoteOnly = BranchList(refs: refs, filter: "origin")
        selection.reconcile(with: remoteOnly)
        #expect(selection.selected(in: remoteOnly)?.name == "origin/main")
    }
}
