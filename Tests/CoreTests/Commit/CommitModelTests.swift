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

@Suite struct ChangeSectionsTests {
    @Test func groupsByKindAndSkipsIgnored() {
        let sections = ChangeSections.build(from: status([
            StatusEntry(path: "Sources/Core/A.swift", workTree: .modified),
            StatusEntry(path: "b.swift", index: .added),
            StatusEntry(path: "new.txt", originalPath: "old.txt", index: .renamed),
            StatusEntry(path: "gone.txt", workTree: .deleted),
            StatusEntry(path: "notes/todo.txt", kind: .untracked),
            StatusEntry(path: "c.txt", kind: .conflicted(.bothModified)),
            StatusEntry(path: "build/out", kind: .ignored),
        ]))
        #expect(sections == [
            CommitFileSection(group: .changes, files: [
                CommitFile(path: "Sources/Core/A.swift", change: .modified), CommitFile(path: "b.swift", change: .added),
                CommitFile(path: "new.txt", oldPath: "old.txt", change: .renamed),
                CommitFile(path: "gone.txt", change: .deleted),
            ]),
            CommitFileSection(group: .unversioned, files: [CommitFile(path: "notes/todo.txt", change: .added)]),
            CommitFileSection(group: .conflicts, files: [CommitFile(path: "c.txt", change: .modified)]),
        ])
        #expect(ChangeGroup.unversioned.isSelectable && !ChangeGroup.conflicts.isSelectable)
    }

    /// `git rm --cached`: git сообщает путь дважды, в списке он один и показан как изменение относительно HEAD.
    @Test func fileRemovedFromIndexButKeptOnDiskIsListedOnce() {
        let removed = status([
            StatusEntry(path: "f.txt", index: .deleted), StatusEntry(path: "f.txt", kind: .untracked),
        ])
        #expect(ChangeSections.build(from: removed) == [
            CommitFileSection(group: .changes, files: [CommitFile(path: "f.txt", change: .deleted)]),
        ])
        #expect(DiffTab.localChanges("f.txt").source(in: removed) == .workingTree("f.txt"))
        let new = status([StatusEntry(path: "f.txt", kind: .untracked)])
        #expect(DiffTab.localChanges("f.txt").source(in: new) == .untracked("f.txt"))
    }

    @Test func statusAgainstHead() {
        #expect(CommitFileStatus(StatusEntry(path: "x", index: .added, workTree: .modified)) == .added)
        #expect(CommitFileStatus(StatusEntry(path: "x", index: .modified, workTree: .deleted)) == .deleted)
        #expect(CommitFileStatus(StatusEntry(path: "x", originalPath: "y", index: .renamed)) == .renamed)
        // Добавлен в индекс и удалён с диска: относительно HEAD изменений нет.
        #expect(CommitFileStatus(StatusEntry(path: "x", index: .added, workTree: .deleted)) == nil)
        #expect(ChangeSections.build(from: status([StatusEntry(path: "x", index: .added, workTree: .deleted)])).isEmpty)
    }
}

/// Список файлов по группам — панель коммита.
@MainActor
@Suite struct GroupedFileListTests {
    private func makeList(_ mode: CommitFileListViewModeModel = .init()) -> CommitFileListState {
        let list = CommitFileListState(mode: mode)
        list.setSections([
            CommitFileSection(group: .changes, files: ["src/a.txt", "src/b.txt"].map { CommitFile(path: $0, change: .modified) }),
            CommitFileSection(group: .unversioned, files: [CommitFile(path: "src/new.txt", change: .added)]),
        ])
        return list
    }

    private let changesSrc = CommitFileRow.ID.directory("src", group: .changes)
    private let newSrc = CommitFileRow.ID.directory("src", group: .unversioned)

    @Test func treeAndListKeepTheGroups() {
        let list = makeList()
        #expect(list.rows.map(\.id) == [
            .group(.changes), changesSrc, .file("src/a.txt"), .file("src/b.txt"),
            .group(.unversioned), newSrc, .file("src/new.txt"),
        ])
        #expect(list.rows.map(\.depth) == [0, 1, 2, 2, 0, 1, 2])
        list.mode.toggle()
        #expect(list.rows.map(\.id) == [
            .group(.changes), .file("src/a.txt"), .file("src/b.txt"), .group(.unversioned), .file("src/new.txt"),
        ])
        #expect(list.neighbor(of: "src/b.txt", direction: .forward) == "src/new.txt")
    }

    @Test func sameDirectoryInTwoGroupsFoldsSeparately() {
        let list = makeList()
        list.selectFile("src/new.txt")
        list.setExpanded(changesSrc, false)
        #expect(list.rows.map(\.id) == [.group(.changes), changesSrc, .group(.unversioned), newSrc, .file("src/new.txt")])
        #expect(list.selectedRow == .file("src/new.txt"), "файл другой группы остаётся выделен")
        #expect(list.neighbor(of: "src/new.txt", direction: .backward) == nil, "свёрнутые файлы не в счёте")
        #expect(list.files(in: [changesSrc]) == ["src/a.txt", "src/b.txt"])
        #expect(list.files(in: [newSrc]) == ["src/new.txt"])
    }

    @Test func groupFoldsWithArrowsInBothModes() {
        let list = makeList()
        list.mode.toggle()
        list.selectRow(.file("src/a.txt"))
        #expect(list.handleTreeArrow(.left) == .select(.group(.changes)))
        list.selectRow(.group(.changes))
        #expect(list.handleTreeArrow(.left) == .handled)
        #expect(list.rows.map(\.id) == [.group(.changes), .group(.unversioned), .file("src/new.txt")])
        list.collapseAll()
        #expect(list.rows.map(\.id) == [.group(.changes), .group(.unversioned)])
        list.expandAll()
        #expect(list.rows.count == 5)
    }

    @Test func firstSelectedFileIsTheTopmostVisibleRow() {
        let list = CommitFileListState(mode: CommitFileListViewModeModel())
        list.setFiles(["a.txt", "src/z.txt"].map { CommitFile(path: $0, change: .modified) })
        list.selectRows([.file("a.txt"), .file("src/z.txt")])
        #expect(list.firstSelectedFile == "src/z.txt", "каталоги в дереве выше файлов")
        list.mode.toggle()
        list.selectRows([.file("a.txt"), .file("src/z.txt")])
        #expect(list.firstSelectedFile == "a.txt")
    }

    @Test func multipleSelectionOpensNothingAndSurvivesReload() {
        let list = makeList()
        #expect(list.selectRows([.file("src/a.txt"), .file("src/new.txt")]) == nil)
        #expect(list.selectedRow == nil && list.selectedFiles == ["src/a.txt", "src/new.txt"])
        #expect(list.firstSelectedFile == "src/a.txt")
        #expect(list.handleTreeArrow(.left) == nil)
        list.setSections([CommitFileSection(group: .changes, files: [CommitFile(path: "src/a.txt", change: .modified)])])
        #expect(list.selectedRows == [.file("src/a.txt")], "исчезнувшая строка не выделена")
        list.setSections([CommitFileSection(group: .changes, files: [CommitFile(path: "z.txt", change: .modified)])])
        #expect(list.selectedRows.isEmpty && list.selectedFile == nil)
        #expect(list.selectRows([.file("z.txt")]) == "z.txt")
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
        #expect(inclusion.selection(for: "f.txt", in: document) == firstBlock)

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
        #expect(inclusion.selection(for: "f.txt", in: document) == DiffSelection())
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
