import Core
import Testing

private func status(_ entries: [StatusEntry], head: String? = "h1") -> WorkingTreeStatus {
    WorkingTreeStatus(branch: BranchStatus(head: head.map(ObjectID.init), name: "main"), entries: entries)
}

/// Дифф изменённого файла: два блока (замена строки b и добавление f).
private let twoBlockDiff = FileDiff(
    oldPath: "f.txt", newPath: "f.txt", change: .modified, oldMode: "100644", newMode: "100644",
    hunks: [DiffHunk(oldStart: 1, oldCount: 5, newStart: 1, newCount: 6, lines: [
        DiffLine(.context, "a"), DiffLine(.removed, "b"), DiffLine(.added, "B"), DiffLine(.context, "c"),
        DiffLine(.context, "d"), DiffLine(.context, "e"), DiffLine(.added, "f"),
    ])])

@Suite struct ChangeTreeTests {
    @Test func groupsByKindAndCompressesDirectoryChains() {
        let tree = ChangeTree.build(from: status([
            StatusEntry(path: "Sources/Core/A.swift", workTree: .modified),
            StatusEntry(path: "Sources/Core/b.swift", index: .added),
            StatusEntry(path: "Sources/UI/V.swift", workTree: .deleted),
            StatusEntry(path: "README.md", index: .modified, workTree: .modified),
            StatusEntry(path: "notes/todo.txt", kind: .untracked),
            StatusEntry(path: "c.txt", kind: .conflicted(.bothModified)),
            StatusEntry(path: "build/out", kind: .ignored),
        ]))
        #expect(tree.map(\.title) == ["Changes", "Unversioned Files", "Merge Conflicts"])
        let changes = tree[0]
        #expect(changes.files.count == 4)
        // Sources — единственный каталог верхнего уровня без файлов: сливается не с Core/UI (их два).
        #expect(changes.children.map(\.title) == ["Sources", "README.md"])
        let sources = changes.children[0]
        #expect(sources.children.map(\.title) == ["Core", "UI"])
        #expect(sources.children[0].children.map(\.title) == ["A.swift", "b.swift"])
        // Цепочка notes → todo.txt: файл внутри единственного каталога.
        #expect(tree[1].children.map(\.title) == ["notes"])
        #expect(tree[1].group == .unversioned && !tree[2].group.isSelectable)
    }

    @Test func singleChildDirectoriesAreMerged() {
        let tree = ChangeTree.build(from: status([StatusEntry(path: "a/b/c/d.txt", workTree: .modified)]))
        let directory = tree[0].children[0]
        #expect(directory.title == "a/b/c")
        #expect(directory.kind == .directory(path: "a/b/c"))
        #expect(directory.children.map(\.title) == ["d.txt"])
    }

    @Test func statusAgainstHead() {
        #expect(CommitFileStatus(StatusEntry(path: "x", index: .added, workTree: .modified)) == .added)
        #expect(CommitFileStatus(StatusEntry(path: "x", index: .modified, workTree: .deleted)) == .deleted)
        #expect(CommitFileStatus(StatusEntry(path: "x", originalPath: "y", index: .renamed)) == .renamed)
        // Добавлен в индекс и удалён с диска: относительно HEAD изменений нет.
        #expect(CommitFileStatus(StatusEntry(path: "x", index: .added, workTree: .deleted)) == nil)
        #expect(ChangeTree.build(from: status([StatusEntry(path: "x", index: .added, workTree: .deleted)])).isEmpty)
    }

    @Test func idsAreStableAcrossRebuilds() {
        let first = ChangeTree.build(from: status([StatusEntry(path: "a/x.txt", workTree: .modified)]))
        let second = ChangeTree.build(from: status([
            StatusEntry(path: "a/x.txt", workTree: .modified), StatusEntry(path: "a/y.txt", workTree: .modified),
        ]))
        #expect(first[0].children[0].id == second[0].children[0].id)
    }
}

@Suite struct CommitInclusionTests {
    @Test func defaultsIncludeTrackedChangesOnly() {
        var inclusion = CommitInclusion()
        inclusion.update(with: status([
            StatusEntry(path: "a.txt", workTree: .modified),
            StatusEntry(path: "new.txt", kind: .untracked),
            StatusEntry(path: "c.txt", kind: .conflicted(.bothModified)),
        ]))
        #expect(inclusion.included == ["a.txt"])
        #expect(inclusion.selectable == ["a.txt", "new.txt"])
        #expect(inclusion.state(of: ["a.txt", "new.txt", "c.txt"]) == .mixed)
        inclusion.set(["c.txt"], included: true)
        #expect(!inclusion.included.contains("c.txt"))
    }

    @Test func userChoiceSurvivesStatusUpdates() {
        var inclusion = CommitInclusion()
        let first = status([StatusEntry(path: "a.txt", workTree: .modified), StatusEntry(path: "u.txt", kind: .untracked)])
        inclusion.update(with: first)
        inclusion.toggle(["a.txt"])
        inclusion.toggle(["u.txt"])
        inclusion.update(with: status(first.entries + [StatusEntry(path: "b.txt", workTree: .modified)]))
        #expect(inclusion.included == ["u.txt", "b.txt"])
        // Файл пропал из status и вернулся: снова по умолчанию.
        inclusion.update(with: status([StatusEntry(path: "b.txt", workTree: .modified)]))
        inclusion.update(with: status([StatusEntry(path: "a.txt", workTree: .modified), StatusEntry(path: "b.txt", workTree: .modified)]))
        #expect(inclusion.included == ["a.txt", "b.txt"])
    }

    @Test func toggleOfMixedGroupIncludesAll() {
        var inclusion = CommitInclusion()
        inclusion.update(with: status([StatusEntry(path: "a", workTree: .modified), StatusEntry(path: "b", workTree: .modified)]))
        inclusion.toggle(["a"])
        #expect(inclusion.state(of: ["a", "b"]) == .mixed)
        inclusion.toggle(["a", "b"])
        #expect(inclusion.state(of: ["a", "b"]) == .on)
        inclusion.toggle(["a", "b"])
        #expect(inclusion.state(of: ["a", "b"]) == .off)
    }

    @Test func diffSelectionMakesFilePartialWholeOrExcluded() throws {
        let document = DiffDocument(diff: twoBlockDiff)
        var inclusion = CommitInclusion()
        inclusion.update(with: status([StatusEntry(path: "f.txt", workTree: .modified)]))

        var firstBlock = DiffSelection()
        firstBlock.set(block: 0, selected: true, in: document)
        inclusion.apply(.lines(firstBlock), document: document, for: "f.txt")
        #expect(inclusion.state(of: "f.txt") == .mixed)
        #expect(inclusion.viewerSelection(for: "f.txt") == firstBlock)

        let changes = try inclusion.changeSet(for: status([StatusEntry(path: "f.txt", workTree: .modified)]))
        guard case .patch(let patch) = changes.files.first?.content else {
            Issue.record("expected a patch")
            return
        }
        #expect(patch.text.contains("+B") && !patch.text.contains("+f"))

        inclusion.apply(.lines(DiffSelection.all(in: document)), document: document, for: "f.txt")
        #expect(inclusion.state(of: "f.txt") == .on && inclusion.partial.isEmpty)

        inclusion.apply(.lines(DiffSelection()), document: document, for: "f.txt")
        #expect(inclusion.state(of: "f.txt") == .off)
        #expect(inclusion.viewerSelection(for: "f.txt") == DiffSelection())
    }

    @Test func headChangeDropsPartialSelections() {
        let document = DiffDocument(diff: twoBlockDiff)
        var inclusion = CommitInclusion()
        let entries = [StatusEntry(path: "f.txt", workTree: .modified)]
        inclusion.update(with: status(entries, head: "h1"))
        var selection = DiffSelection()
        selection.set(block: 1, selected: true, in: document)
        inclusion.apply(.lines(selection), document: document, for: "f.txt")
        inclusion.update(with: status(entries, head: "h1"))
        #expect(inclusion.state(of: "f.txt") == .mixed)
        inclusion.update(with: status(entries, head: "h2"))
        #expect(inclusion.state(of: "f.txt") == .on)
    }

    @Test func renameCommitsOriginalPathToo() throws {
        var inclusion = CommitInclusion()
        let current = status([StatusEntry(path: "new.txt", originalPath: "old.txt", index: .renamed)])
        inclusion.update(with: current)
        let changes = try inclusion.changeSet(for: current)
        #expect(changes.files == [CommitChangeSet.File(path: "new.txt", originalPath: "old.txt")])
        #expect(changes.paths == ["old.txt", "new.txt"])
    }

    @Test func refreshedPartialCarriesSelectionOrExcludesFile() {
        let document = DiffDocument(diff: twoBlockDiff)
        var inclusion = CommitInclusion()
        inclusion.update(with: status([StatusEntry(path: "f.txt", workTree: .modified)]))
        var selection = DiffSelection()
        selection.set(block: 0, selected: true, in: document)
        inclusion.apply(.lines(selection), document: document, for: "f.txt")
        inclusion.refreshPartial("f.txt", with: document)
        #expect(inclusion.partial["f.txt"]?.selection == selection)
        inclusion.refreshPartial("f.txt", with: nil)
        #expect(inclusion.state(of: "f.txt") == .off)
    }
}

@Suite struct CommitMessageHistoryTests {
    @Test func recentFirstWithoutDuplicatesAndLimited() {
        var history = CommitMessageHistory()
        history.record("first\n")
        history.record("   ")
        history.record("second")
        history.record("first")
        #expect(history.messages == ["first", "second"])
        for index in 0..<30 { history.record("m\(index)") }
        #expect(history.messages.count == CommitMessageHistory.limit)
        #expect(history.messages.first == "m29")
    }

    @Test func initKeepsStoredOrder() {
        #expect(CommitMessageHistory(messages: ["new", "old", "new"]).messages == ["new", "old"])
    }
}

@Suite struct PushPlanTests {
    private let origin = Remote(name: "origin", fetchURL: "u", pushURL: "u")
    private let fork = Remote(name: "fork", fetchURL: "f", pushURL: "f")

    @Test func upstreamUsesConfiguredPush() throws {
        let options = try PushPlan.options(for: BranchStatus(name: "main", upstream: "origin/main"), remotes: [origin])
        #expect(options == PushOptions())
    }

    @Test func withoutUpstreamPrefersOriginAndSetsUpstream() throws {
        let options = try PushPlan.options(for: BranchStatus(name: "feature"), remotes: [fork, origin])
        #expect(options == PushOptions(remote: "origin", refspec: "feature", setUpstream: true))
        let single = try PushPlan.options(for: BranchStatus(name: "feature"), remotes: [fork])
        #expect(single.remote == "fork")
    }

    @Test func refusesDetachedAndAmbiguous() {
        #expect(throws: PushPlan.Failure.detachedHead) { try PushPlan.options(for: BranchStatus(), remotes: [origin]) }
        #expect(throws: PushPlan.Failure.noRemote) { try PushPlan.options(for: BranchStatus(name: "m"), remotes: []) }
        let upstreamless = Remote(name: "up", fetchURL: "x", pushURL: "x")
        #expect(throws: PushPlan.Failure.ambiguousRemote(["fork", "up"])) {
            try PushPlan.options(for: BranchStatus(name: "m"), remotes: [fork, upstreamless])
        }
    }
}

@Suite struct RollbackPlanTests {
    @Test func restoresTrackedUnstagesAddedSkipsUntracked() {
        let plan = RollbackPlan(entries: [
            StatusEntry(path: "m.txt", index: .modified, workTree: .modified),
            StatusEntry(path: "w.txt", workTree: .modified),
            StatusEntry(path: "add.txt", index: .added),
            StatusEntry(path: "new.txt", originalPath: "old.txt", index: .renamed),
            StatusEntry(path: "u.txt", kind: .untracked),
            StatusEntry(path: "c.txt", kind: .conflicted(.bothModified)),
        ])
        #expect(plan.unstage == ["m.txt", "add.txt", "new.txt", "old.txt"])
        #expect(plan.restore == ["m.txt", "w.txt", "old.txt"])
    }
}
