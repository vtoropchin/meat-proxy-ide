import Core
import Observation
import Testing

/// Фейковый git для лога: история по ревизиям, файлы коммитов, запись действий.
private actor LogGitState {
    var history: [String: [Commit]] = [:]
    var refs: [Ref] = []
    var files: [ObjectID: [FileDiff]] = [:]
    var queries: [LogQuery] = []
    var actions: [String] = []
    var actionError: GitError?
    var branchStatus = BranchStatus(name: "main")

    func set(branchStatus: BranchStatus) { self.branchStatus = branchStatus }
    func set(history: [String: [Commit]]) { self.history = history }
    func set(refs: [Ref]) { self.refs = refs }
    func set(files: [ObjectID: [FileDiff]]) { self.files = files }
    func set(actionError: GitError?) { self.actionError = actionError }

    func log(_ query: LogQuery) -> [Commit] {
        queries.append(query)
        let key: String
        switch query.revisions {
        case .all: key = "--all"
        case .head: key = "HEAD"
        case .revisions(let list): key = list.joined(separator: " ")
        }
        let commits = history[key] ?? []
        return query.maxCount.map { Array(commits.prefix($0)) } ?? commits
    }

    func record(_ action: String) throws {
        actions.append(action)
        if let actionError { throw actionError }
    }
}

private struct LogGit: GitClient {
    let state = LogGitState()

    func status() async throws -> WorkingTreeStatus { WorkingTreeStatus(branch: await state.branchStatus, entries: []) }
    func inProgressOperation() async throws -> InProgressOperation { .none }
    func diff(_ target: DiffTarget, paths: [RepoPath], contextLines: Int) async throws -> [FileDiff] {
        guard case .commit(let id) = target else { return [] }
        return await state.files[id] ?? []
    }
    func content(of path: RepoPath, at version: FileVersion) async throws -> [UInt8] { [] }
    func log(_ query: LogQuery) async throws -> [Commit] { await state.log(query) }
    func refs() async throws -> [Ref] { await state.refs }
    func remotes() async throws -> [Remote] { [] }
    func stage(_ paths: [RepoPath]) async throws {}
    func unstage(_ paths: [RepoPath]) async throws {}
    func applyToIndex(_ patch: IndexPatch) async throws {}
    func discardWorkingTreeChanges(_ paths: [RepoPath]) async throws {}
    func commit(message: String, options: CommitOptions) async throws -> ObjectID { ObjectID("0") }
    func fetch(_ options: FetchOptions) async throws {}
    func pull(_ options: PullOptions) async throws {}
    func push(_ options: PushOptions) async throws {}
    func checkout(_ target: CheckoutTarget) async throws {
        guard case .detached(let revision) = target else { return }
        try await state.record("checkout \(revision)")
    }
    func createBranch(_ name: String, startPoint: String?) async throws {}
    func deleteBranch(_ name: String, force: Bool) async throws {}
    func merge(_ revision: String, options: MergeOptions) async throws {}
    func rebase(onto revision: String) async throws {}
    func control(_ operation: InProgressOperation, _ action: OperationControl) async throws {}
    func cherryPick(_ commit: ObjectID, mainline: Int?) async throws {
        try await state.record("cherry-pick \(commit) \(mainline.map(String.init) ?? "-")")
    }
    func revert(_ commit: ObjectID, mainline: Int?) async throws {
        try await state.record("revert \(commit) \(mainline.map(String.init) ?? "-")")
    }
}

@MainActor
@Suite struct GitLogModelTests {
    private let history = [
        c("m", ["b", "f"], subject: "Merge feature", author: "Alice"),
        c("b", ["a"], subject: "Fix parser", author: "Bob"),
        c("f", ["a"], subject: "Add feature", author: "Alice"),
        c("a", subject: "Initial", author: "Bob"),
    ]

    private func makeModel(limit: Int = 100) async -> (GitLogModel, LogGit) {
        let (model, git, _) = await makeModelWithRepository(limit: limit)
        return (model, git)
    }

    private func makeModelWithRepository(
        limit: Int = 100, fileListMode: CommitFileListViewModeModel? = nil
    ) async -> (GitLogModel, LogGit, Repository) {
        let git = LogGit()
        await git.state.set(history: ["--all": history, "refs/heads/feature": [history[2], history[3]]])
        await git.state.set(refs: [
            Ref(fullName: "refs/heads/main", kind: .localBranch, target: ObjectID("m"), isHead: true),
            Ref(fullName: "refs/heads/feature", kind: .localBranch, target: ObjectID("f")),
            Ref(fullName: "refs/remotes/origin/main", kind: .remoteBranch, target: ObjectID("b")),
        ])
        let repository = Repository(root: RepositoryRoot(path: "/r"), git: git)
        await repository.refresh()
        return (GitLogModel(repository: repository, limit: limit, fileListMode: fileListMode), git, repository)
    }

    @Test func reloadReadsAllRefsInTopoOrderWithGraph() async {
        let (model, git) = await makeModel()
        await model.reload()

        #expect(model.commits.map(\.id.hex) == ["m", "b", "f", "a"])
        #expect(model.visible == [0, 1, 2, 3])
        #expect(model.graph.rows.count == 4)
        #expect(model.graph.maxWidth == 2)
        #expect(model.showsGraph)
        #expect(!model.isTruncated && !model.isLoading && model.loadError == nil)
        let query = await git.state.queries.last
        #expect(query?.revisions == .all && query?.topoOrder == true)
        #expect(model.refsByCommit[ObjectID("m")]?.map(\.shortName) == ["main"])
        #expect(model.branches.map(\.shortName) == ["main", "feature", "origin/main"])
    }

    @Test func limitTruncatesHistory() async {
        let (model, _) = await makeModel(limit: 2)
        await model.reload()
        #expect(model.commits.count == 2)
        #expect(model.isTruncated)
    }

    @Test func authorAndTextFilterWithoutRereading() async {
        let (model, git) = await makeModel()
        await model.reload()
        let reads = await git.state.queries.count

        model.filter.author = "alice"
        #expect(model.visible == [0, 2])
        #expect(!model.showsGraph, "в отобранных строках нет промежуточных коммитов — граф не рисуется")
        #expect(model.commit(atRow: 1).id.hex == "f")
        #expect(model.row(of: ObjectID("f")) == 1)
        #expect(model.row(of: ObjectID("b")) == nil)

        model.filter.text = "FEATURE"
        #expect(model.visible == [0, 2])
        model.filter.text = "merge"
        #expect(model.visible == [0])
        model.filter = LogFilter()
        #expect(model.visible == [0, 1, 2, 3])
        #expect(await git.state.queries.count == reads)
    }

    @Test func textFilterMatchesHashPrefix() {
        let commit = c("abc123", subject: "x")
        #expect(LogFilter(text: "ABC").predicate()(commit))
        #expect(!LogFilter(text: "123").predicate()(commit))
        #expect(LogFilter(author: "  dev ").predicate()(commit), "пробелы по краям не мешают")
        #expect(!LogFilter(author: "   ").narrowsCommits)
    }

    @Test func branchFilterRereadsHistory() async {
        let (model, git) = await makeModel()
        await model.reload()
        model.filter.branch = .branch("refs/heads/feature")
        await model.waitUntilLoaded()
        #expect(model.commits.map(\.id.hex) == ["f", "a"])
        #expect(await git.state.queries.last?.revisions == .revisions(["refs/heads/feature"]))
    }

    @Test func selectionLoadsCommitFiles() async {
        let (model, git) = await makeModel()
        await git.state.set(files: [
            ObjectID("b"): [
                FileDiff(oldPath: "src/a.swift", newPath: "src/a.swift", change: .modified),
                FileDiff(oldPath: "old.txt", newPath: "new.txt", change: .renamed),
                FileDiff(oldPath: "gone.txt", newPath: nil, change: .deleted),
            ]
        ])
        await model.reload()

        model.select(ObjectID("b"))
        #expect(model.details?.commit.subject == "Fix parser")
        await model.waitForDetails()
        #expect(model.details?.files == [
            CommitFile(path: "src/a.swift", change: .modified),
            CommitFile(path: "new.txt", oldPath: "old.txt", change: .renamed),
            CommitFile(path: "gone.txt", change: .deleted),
        ])
    }

    @Test func neighborFilesFollowTheListAndSelectedFileResetsWithTheCommit() async {
        let (model, git) = await makeModel()
        await git.state.set(files: [
            ObjectID("b"): [
                FileDiff(oldPath: "x/a.swift", newPath: "x/a.swift", change: .modified),
                FileDiff(oldPath: "b.txt", newPath: "b.txt", change: .modified),
                FileDiff(oldPath: "c.txt", newPath: "c.txt", change: .modified),
            ]
        ])
        await model.reload()
        model.select(ObjectID("b"))
        #expect(model.neighborFile(of: "x/a.swift", in: ObjectID("b"), direction: .forward) == nil)  // файлы не прочитаны
        await model.waitForDetails()
        #expect(model.neighborFile(of: "x/a.swift", in: ObjectID("b"), direction: .forward) == "b.txt")
        #expect(model.neighborFile(of: "b.txt", in: ObjectID("b"), direction: .backward) == "x/a.swift")
        #expect(model.neighborFile(of: "x/a.swift", in: ObjectID("b"), direction: .backward) == nil)
        #expect(model.neighborFile(of: "c.txt", in: ObjectID("b"), direction: .forward) == nil)
        #expect(model.neighborFile(of: "b.txt", in: ObjectID("other"), direction: .forward) == nil)
        model.selectFile("b.txt")
        model.select(ObjectID("b"))
        #expect(model.selectedFile == "b.txt")
        model.select(ObjectID("m"))
        #expect(model.selectedFile == nil)
    }

    /// Модель с коммитом `b`, меняющим файлы в порядке git: README.md, src/a.swift, src/z/b.swift, zz.txt.
    private func makeFileListModel(fileListMode: CommitFileListViewModeModel? = nil) async -> GitLogModel {
        let (model, git, _) = await makeModelWithRepository(fileListMode: fileListMode)
        let paths: [RepoPath] = ["README.md", "src/a.swift", "src/z/b.swift", "zz.txt"]
        await git.state.set(files: [
            ObjectID("b"): paths.map { FileDiff(oldPath: $0, newPath: $0, change: .modified) }
        ])
        await model.reload()
        model.select(ObjectID("b"))
        await model.waitForDetails()
        return model
    }

    @Test func treeRowsShowAllFilesWithDirectoriesExpanded() async {
        let model = await makeFileListModel()
        #expect(model.fileListMode.mode == .tree)
        #expect(model.fileRows.map(\.id) == [
            .directory("src"), .directory("src/z"), .file("src/z/b.swift"), .file("src/a.swift"),
            .file("README.md"), .file("zz.txt"),
        ])
        model.toggleFileListMode()
        #expect(model.fileRows.map(\.id) == [
            .file("README.md"), .file("src/a.swift"), .file("src/z/b.swift"), .file("zz.txt"),
        ])
    }

    @Test func neighborFilesFollowTheVisibleOrderOfTheMode() async {
        let model = await makeFileListModel()
        let commit = ObjectID("b")
        #expect(model.neighborFile(of: "src/z/b.swift", in: commit, direction: .forward) == "src/a.swift")
        #expect(model.neighborFile(of: "src/a.swift", in: commit, direction: .forward) == "README.md")
        #expect(model.neighborFile(of: "README.md", in: commit, direction: .backward) == "src/a.swift")
        model.setDirectory("src", expanded: false)
        #expect(model.neighborFile(of: "README.md", in: commit, direction: .backward) == nil)
        model.toggleFileListMode()
        #expect(model.neighborFile(of: "src/z/b.swift", in: commit, direction: .forward) == "zz.txt")
        #expect(model.neighborFile(of: "README.md", in: commit, direction: .forward) == "src/a.swift")
    }

    @Test func selectingDirectoryOpensNothingAndKeepsSelectedFile() async {
        let model = await makeFileListModel()
        #expect(model.selectFileRow(.file("src/a.swift")) == "src/a.swift")
        #expect(model.selectFileRow(.directory("src/z")) == nil)
        #expect(model.selectedFileRow == .directory("src/z"))
        #expect(model.selectedFile == "src/a.swift")
        model.selectFile("zz.txt")
        #expect(model.selectedFileRow == .file("zz.txt"))
    }

    @Test func collapsingDirectoryWithSelectedFileSelectsTheDirectory() async {
        let model = await makeFileListModel()
        model.selectFile("src/z/b.swift")
        model.toggleDirectory("src")
        #expect(model.collapsedDirectories == ["src"])
        #expect(model.selectedFileRow == .directory("src"))
        model.toggleDirectory("src")
        #expect(model.collapsedDirectories.isEmpty)
    }

    @Test func modeSwitchKeepsSelectedFileVisible() async {
        let model = await makeFileListModel()
        model.selectFile("src/z/b.swift")
        model.setDirectory("src/z", expanded: false)
        model.toggleFileListMode()
        #expect(model.selectedFileRow == .file("src/z/b.swift"))
        model.toggleFileListMode()
        #expect(model.selectedFileRow == .file("src/z/b.swift"))
        #expect(model.fileRows.map(\.id).contains(.file("src/z/b.swift")))
    }

    @Test func collapsingDirectoryWithSelectedDirectoryInsideSelectsTheCollapsedOne() async {
        let model = await makeFileListModel()
        model.selectFile("README.md")
        model.selectFileRow(.directory("src/z"))
        model.setDirectory("src", expanded: false)
        #expect(model.selectedFileRow == .directory("src"))
        #expect(model.fileRows.map(\.id).contains(.directory("src")), "выделение — на видимой строке")
        #expect(model.selectedFile == "README.md")
    }

    @Test func collapsingUnrelatedDirectoryKeepsSelectedDirectory() async {
        let model = await makeFileListModel()
        model.selectFileRow(.directory("src"))
        model.setDirectory("src/z", expanded: false)
        #expect(model.selectedFileRow == .directory("src"), "предок сворачиваемого остаётся выделен")
    }

    @Test func modeChangeFromAnotherWindowRevealsSelectedFile() async {
        let mode = CommitFileListViewModeModel()
        let a = await makeFileListModel(fileListMode: mode)
        let b = await makeFileListModel(fileListMode: mode)
        a.selectFile("src/z/b.swift")
        a.setDirectory("src", expanded: false)
        a.setDirectory("src/z", expanded: false)
        b.toggleFileListMode()
        b.toggleFileListMode()
        #expect(mode.mode == .tree)
        #expect(a.collapsedDirectories.isEmpty)
        #expect(a.selectedFileRow == .file("src/z/b.swift"))
        #expect(a.fileRows.map(\.id).contains(.file("src/z/b.swift")))
    }

    @Test func modeChangeFromAnotherWindowDropsDirectorySelection() async {
        let mode = CommitFileListViewModeModel()
        let a = await makeFileListModel(fileListMode: mode)
        a.selectFile("zz.txt")
        a.selectFileRow(.directory("src"))
        mode.toggle()
        mode.toggle()
        #expect(a.selectedFileRow == .file("zz.txt"))
    }

    @Test func modeObserverDoesNotKeepTheModelAlive() async {
        let mode = CommitFileListViewModeModel()
        var model: GitLogModel? = GitLogModel(
            repository: Repository(root: RepositoryRoot(path: "/r"), git: LogGit()), fileListMode: mode)
        weak let released = model
        model = nil
        #expect(released == nil)
        mode.toggle()
    }

    /// Соседи F7 наблюдаемы: встраивание диффа узнаёт о смене видимого порядка.
    @Test func neighborChangesAreObservable() async {
        let mode = CommitFileListViewModeModel()
        let model = await makeFileListModel(fileListMode: mode)
        let commit = ObjectID("b")
        func changes(_ action: () -> Void) -> Bool {
            let flag = Flag()
            withObservationTracking {
                _ = model.neighborFile(of: "README.md", in: commit, direction: .backward)
            } onChange: {
                flag.value = true
            }
            action()
            return flag.value
        }
        #expect(model.neighborFile(of: "README.md", in: commit, direction: .backward) == "src/a.swift")
        #expect(changes { model.setDirectory("src", expanded: false) })
        #expect(model.neighborFile(of: "README.md", in: commit, direction: .backward) == nil)
        #expect(changes { model.setDirectory("src", expanded: true) })
        #expect(changes { mode.toggle() })
        #expect(model.neighborFile(of: "README.md", in: commit, direction: .backward) == nil)
    }

    private final class Flag: @unchecked Sendable {
        var value = false
    }

    @Test func directoriesAreExpandedAgainForAnotherCommit() async {
        let model = await makeFileListModel()
        model.setDirectory("src", expanded: false)
        model.select(ObjectID("b"))
        #expect(model.collapsedDirectories == ["src"], "тот же коммит свёрнутость не меняет")
        model.select(ObjectID("m"))
        #expect(model.collapsedDirectories.isEmpty)
    }

    @Test func selectionIsClearedWhenCommitLeavesHistory() async {
        let (model, _) = await makeModel()
        await model.reload()
        model.select(ObjectID("m"))
        model.filter.branch = .branch("refs/heads/feature")
        await model.waitUntilLoaded()
        #expect(model.selection == nil && model.details == nil)
    }

    @Test func actionsGoThroughRepositoryWithMainlineForMerges() async {
        let (model, git) = await makeModel()
        await model.reload()

        await model.perform(.cherryPick, on: model.commits[0])
        await model.perform(.revert, on: model.commits[1])
        await model.perform(.checkout, on: model.commits[2])

        #expect(await git.state.actions == ["cherry-pick m 1", "revert b -", "checkout f"])
        #expect(model.actionError == nil)
    }

    @Test func actionErrorIsKept() async {
        let (model, git) = await makeModel()
        await model.reload()
        await git.state.set(actionError: GitError(kind: .conflicts, message: "could not apply"))

        await model.perform(.cherryPick, on: model.commits[1])
        #expect(model.actionError?.kind == .conflicts)
        #expect(!model.isPerformingAction)
    }

    @Test func refsChangeTriggersReloadOnlyWhenRefsDiffer() async {
        let (model, git, repository) = await makeModelWithRepository()
        await model.reload()
        let reads = await git.state.queries.count

        await model.refsChanged()
        #expect(await git.state.queries.count == reads, "ссылки те же — лог не перечитывается")

        await git.state.set(refs: [Ref(fullName: "refs/heads/main", kind: .localBranch, target: ObjectID("b"), isHead: true)])
        await repository.refresh()
        await model.refsChanged()
        #expect(await git.state.queries.count == reads + 1)
        #expect(model.refsByCommit[ObjectID("m")] == nil)
    }

    @Test func observedRefsChangeReloadsByItself() async {
        let (model, git, repository) = await makeModelWithRepository()
        await model.reload()
        model.startObservingRefs()
        let reads = await git.state.queries.count

        await git.state.set(refs: [Ref(fullName: "refs/heads/main", kind: .localBranch, target: ObjectID("b"), isHead: true)])
        await repository.refresh()
        for _ in 0..<50 where await git.state.queries.count == reads { await Task.yield() }
        await model.waitUntilLoaded()
        #expect(await git.state.queries.count == reads + 1)
        #expect(model.refsByCommit[ObjectID("b")]?.first?.shortName == "main")
    }

    @Test func deletedFilterBranchFallsBackToAllBranches() async {
        let (model, git, repository) = await makeModelWithRepository()
        model.filter.branch = .branch("refs/heads/feature")
        await model.waitUntilLoaded()

        await git.state.set(refs: [Ref(fullName: "refs/heads/main", kind: .localBranch, target: ObjectID("m"), isHead: true)])
        await repository.refresh()
        await model.refsChanged()
        #expect(model.filter.branch == .all)
        #expect(await git.state.queries.last?.revisions == .all)
        #expect(model.commits.count == 4)
    }

    @Test func headFilterReadsHead() async {
        let (model, git) = await makeModel()
        await model.reload()
        await git.state.set(history: ["HEAD": [history[1], history[3]]])
        model.filter.branch = .head
        await model.waitUntilLoaded()
        #expect(model.commits.map(\.id.hex) == ["b", "a"])
        #expect(await git.state.queries.last?.revisions == .head)
        #expect(model.showsGraph)
    }

    @Test func unbornHeadShowsEmptyLogWithoutError() async {
        let (model, git, repository) = await makeModelWithRepository()
        await git.state.set(history: [:])
        await git.state.set(refs: [])
        await git.state.set(branchStatus: BranchStatus(name: "main"))
        await repository.refresh()
        model.filter.branch = .head
        await model.waitUntilLoaded()
        #expect(model.commits.isEmpty && model.loadError == nil)
    }

    @Test func headFilterRereadsWhenCurrentBranchChanges() async {
        let (model, git, repository) = await makeModelWithRepository()
        await git.state.set(branchStatus: BranchStatus(head: ObjectID("m"), name: "main"))
        await repository.refresh()
        model.filter.branch = .head
        await model.waitUntilLoaded()
        let reads = await git.state.queries.count

        // Те же ссылки, другая текущая ветка на том же коммите.
        await git.state.set(branchStatus: BranchStatus(head: ObjectID("m"), name: "other"))
        await repository.refresh()
        await model.refsChanged()
        #expect(await git.state.queries.count == reads + 1)
        #expect(await git.state.queries.last?.revisions == .head)

        await model.refsChanged()
        #expect(await git.state.queries.count == reads + 1, "HEAD тот же — лог не перечитывается")
    }

    @Test func headFilterRereadsOnDetachedCheckoutWithoutRefChanges() async {
        let (model, git, repository) = await makeModelWithRepository()
        await git.state.set(branchStatus: BranchStatus(head: ObjectID("b")))
        await repository.refresh()
        model.filter.branch = .head
        await model.waitUntilLoaded()
        model.startObservingRefs()
        let reads = await git.state.queries.count

        await git.state.set(history: ["HEAD": [history[2], history[3]]])
        await git.state.set(branchStatus: BranchStatus(head: ObjectID("f")))
        await repository.refresh()
        for _ in 0..<50 where await git.state.queries.count == reads { await Task.yield() }
        await model.waitUntilLoaded()
        #expect(await git.state.queries.count == reads + 1)
        #expect(model.commits.map(\.id.hex) == ["f", "a"])
    }

    @Test func allFilterIgnoresAttachedHeadChangeWithoutRefChanges() async {
        let (model, git, repository) = await makeModelWithRepository()
        await git.state.set(branchStatus: BranchStatus(head: ObjectID("m"), name: "main"))
        await repository.refresh()
        await model.reload()
        let reads = await git.state.queries.count
        await git.state.set(branchStatus: BranchStatus(head: ObjectID("f"), name: "main"))
        await repository.refresh()
        await model.refsChanged()
        #expect(await git.state.queries.count == reads)
    }

    @Test func allFilterRereadsWhenDetachedHeadMovesWithoutRefChanges() async {
        let (model, git, repository) = await makeModelWithRepository()
        await git.state.set(branchStatus: BranchStatus(head: ObjectID("b")))
        await repository.refresh()
        await model.reload()
        let reads = await git.state.queries.count

        let new = c("n", ["b"], subject: "Detached work")
        await git.state.set(history: ["--all": [new] + history])
        await git.state.set(branchStatus: BranchStatus(head: ObjectID("n")))
        await repository.refresh()
        await model.refsChanged()
        #expect(await git.state.queries.count == reads + 1)
        #expect(await git.state.queries.last?.revisions == .all)
        #expect(model.commits.first?.id.hex == "n")

        await model.refsChanged()
        #expect(await git.state.queries.count == reads + 1, "HEAD тот же — лог не перечитывается")

        // Ссылки и HEAD изменились вместе — одна загрузка.
        await git.state.set(refs: [Ref(fullName: "refs/heads/main", kind: .localBranch, target: ObjectID("b"))])
        await git.state.set(branchStatus: BranchStatus(head: ObjectID("f")))
        await repository.refresh()
        await model.refsChanged()
        await model.refsChanged()
        #expect(await git.state.queries.count == reads + 2)
    }

    @Test func branchFilterIgnoresDetachedHeadMove() async {
        let (model, git, repository) = await makeModelWithRepository()
        await git.state.set(branchStatus: BranchStatus(head: ObjectID("b")))
        await repository.refresh()
        model.filter.branch = .branch("refs/heads/feature")
        await model.waitUntilLoaded()
        let reads = await git.state.queries.count

        await git.state.set(branchStatus: BranchStatus(head: ObjectID("f")))
        await repository.refresh()
        await model.refsChanged()
        #expect(await git.state.queries.count == reads)
    }

    @Test func headFilterSurvivesBranchDeletion() async {
        let (model, git, repository) = await makeModelWithRepository()
        model.filter.branch = .head
        await model.waitUntilLoaded()

        await git.state.set(refs: [Ref(fullName: "refs/heads/main", kind: .localBranch, target: ObjectID("m"), isHead: true)])
        await repository.refresh()
        await model.refsChanged()
        #expect(model.filter.branch == .head)
        #expect(await git.state.queries.last?.revisions == .head)
    }

    @Test func supersededReloadDoesNotClearHistoryOrSelection() async {
        let (model, _) = await makeModel()
        await model.reload()
        model.select(ObjectID("b"))
        let first = model.startReload()
        let second = model.startReload()
        await first.value
        #expect(model.commits.count == 4, "результат отменённой загрузки не применяется")
        #expect(model.selection == ObjectID("b"))
        await second.value
        #expect(model.loadError == nil && model.selection == ObjectID("b"))
    }
}
