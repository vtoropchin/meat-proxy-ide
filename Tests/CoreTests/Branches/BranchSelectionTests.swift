import Testing
@testable import Core

private func ref(_ name: String, head: Bool = false) -> Ref {
    let kind: Ref.Kind = name.hasPrefix("refs/heads/") ? .localBranch : .remoteBranch
    return Ref(fullName: name, kind: kind, target: ObjectID("aaa"), isHead: head)
}

private let refs = [
    ref("refs/heads/alpha"), ref("refs/heads/main", head: true), ref("refs/heads/feat/one"),
    ref("refs/heads/feat/two"), ref("refs/heads/zeta"),
    ref("refs/remotes/origin/main"), ref("refs/remotes/origin/HEAD"),
]

private func rows(filter: String = "", expansion: [String: Bool] = [:]) -> [BranchTreeRow] {
    BranchTreeSection.sections(refs: refs, filter: filter, expansion: expansion).flatMap(\.rows)
}

private let feat = "folder:local:feat"
private let origin = "folder:remote:origin"

/// Выбор строки попапа веток: начальный, стрелки по видимым строкам, →/← у папок, сохранение при фильтре.
@Suite struct BranchSelectionTests {
    private func selected(_ selection: BranchSelection, _ rows: [BranchTreeRow]) -> String? {
        selection.selected(in: rows)?.title
    }

    @Test func startsOnCurrentBranch() {
        let visible = rows()
        #expect(visible.map(\.title) == ["main", "feat", "alpha", "zeta", "origin"])
        #expect(selected(BranchSelection(in: visible), visible) == "main")
    }

    @Test func startsOnFirstBranchWithoutCurrentAndIsEmptyForNoRows() {
        let filtered = rows(filter: "feat/t")
        #expect(filtered.map(\.title) == ["feat", "two"])
        #expect(selected(BranchSelection(in: filtered), filtered) == "two")
        #expect(BranchSelection(in: rows(filter: "nothing")).selectedID == nil)
    }

    @Test func startsOnFirstFolderWhenNoBranchIsVisible() {
        let folders = BranchTreeSection.sections(refs: [ref("refs/heads/a/b")], filter: "", expansion: [:])[0].rows
        #expect(selected(BranchSelection(in: folders), folders) == "a")
    }

    @Test func arrowsMoveOverFoldersAndBranchesAcrossSectionsAndWrap() {
        let visible = rows()
        var selection = BranchSelection(in: visible)
        selection.move(by: 1, in: visible)
        #expect(selected(selection, visible) == "feat")
        selection.move(by: 3, in: visible)
        #expect(selected(selection, visible) == "origin")
        selection.move(by: 1, in: visible)
        #expect(selected(selection, visible) == "main")
        selection.move(by: -1, in: visible)
        #expect(selected(selection, visible) == "origin")
    }

    @Test func arrowsSkipHiddenChildren() {
        let open = rows(expansion: [feat: true])
        var selection = BranchSelection(in: open)
        selection.move(by: 2, in: open)
        #expect(selected(selection, open) == "one")
        let closed = rows()
        selection.move(by: 1, in: closed)  // строка скрыта: вниз — к первой
        #expect(selected(selection, closed) == "main")
    }

    @Test func moveOnEmptyRowsClearsSelection() {
        var selection = BranchSelection(in: rows())
        selection.move(by: 1, in: [])
        #expect(selection.selectedID == nil)
    }

    @Test func rightExpandsCollapsedFolderOnly() {
        let closed = rows()
        var selection = BranchSelection(in: closed)
        #expect(selection.arrowRight(in: closed) == nil)  // ветка
        selection.select(id: feat)
        #expect(selection.arrowRight(in: closed) == BranchFolderChange(id: feat, expanded: true))
        #expect(selection.arrowRight(in: rows(expansion: [feat: true])) == nil)
    }

    @Test func leftCollapsesExpandedFolder() {
        let open = rows(expansion: [feat: true])
        var selection = BranchSelection(in: open)
        selection.select(id: feat)
        #expect(selection.arrowLeft(in: open) == BranchFolderChange(id: feat, expanded: false))
        #expect(selection.selectedID == feat)
    }

    @Test func leftOnBranchGoesToParentFolder() {
        let open = rows(expansion: [feat: true])
        var selection = BranchSelection(in: open)
        selection.select(id: "refs/heads/feat/two")
        #expect(selection.arrowLeft(in: open) == nil)
        #expect(selection.selectedID == feat)
    }

    @Test func leftOnTopLevelRowDoesNothing() {
        let visible = rows()
        var selection = BranchSelection(in: visible)
        #expect(selection.arrowLeft(in: visible) == nil)
        #expect(selected(selection, visible) == "main")
        selection.select(id: origin)
        #expect(selection.arrowLeft(in: visible) == nil)
        #expect(selection.selectedID == origin)
    }

    @Test func reconcileKeepsVisibleSelectionOtherwisePrefersCurrent() {
        var selection = BranchSelection(in: rows())
        selection.select(id: "refs/heads/zeta")
        selection.reconcile(with: rows(filter: "z"))
        #expect(selection.selectedID == "refs/heads/zeta")
        selection.reconcile(with: rows(filter: "ma"))
        #expect(selection.selectedID == "refs/heads/main")
        selection.select(id: "refs/heads/alpha")
        let remoteOnly = rows(filter: "origin")
        selection.reconcile(with: remoteOnly)
        #expect(selection.selectedID == "refs/remotes/origin/main")
    }

    /// Папки показаны раньше веток, но запасной выбор идёт по полному имени: Enter после `dev` — ветка `dev`.
    @Test func fallbackPrefersFullNameOrderOverDisplayOrder() {
        let refs = [
            ref("refs/heads/feat/dev-tools"), ref("refs/heads/dev"), ref("refs/heads/main", head: true),
            ref("refs/remotes/origin/a-dev"),
        ]
        let found = BranchTreeSection.sections(refs: refs, filter: "dev", expansion: [:]).flatMap(\.rows)
        #expect(found.first { $0.entry != nil }?.title == "dev-tools")
        #expect(BranchSelection(in: found).selectedID == "refs/heads/dev")
    }

    @Test func reconcileMovesFromFolderToBranchWhileFiltering() {
        var selection = BranchSelection(in: rows())
        selection.select(id: feat)
        selection.reconcile(with: rows(filter: "feat/t"), preferringBranch: true)
        #expect(selection.selectedID == "refs/heads/feat/two")
    }
}
