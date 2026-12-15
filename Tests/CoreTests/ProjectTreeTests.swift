@testable import Core
import Testing

// MARK: - Фейки портов

/// Файловая система в памяти: абсолютный путь каталога → элементы.
private actor FakeDirectories: DirectoryListing {
    var directories: [String: [DirectoryEntry]] = [:]
    var reads: [String] = []

    var failing = false

    func set(_ path: String, _ entries: [DirectoryEntry]) { directories[path] = entries }
    func set(failing: Bool) { self.failing = failing }

    func entries(atPath path: String) async throws -> [DirectoryEntry] {
        reads.append(path)
        if failing { throw GitError(kind: .commandFailed) }
        return directories[path] ?? []
    }
}

/// Правила игнорирования: точные пути (каталоги — с `/`), учёт вызовов.
private actor FakeIgnoreRules: IgnoreChecking {
    var ignored: Set<RepoPath> = []
    var calls: [[RepoPath]] = []

    func set(_ ignored: Set<RepoPath>) { self.ignored = ignored }

    func ignoredPaths(_ paths: [RepoPath]) async throws -> Set<RepoPath> {
        calls.append(paths.sorted())
        return Set(paths.filter(ignored.contains))
    }
}

private func file(_ name: String) -> DirectoryEntry { DirectoryEntry(name: name, isDirectory: false) }
private func dir(_ name: String) -> DirectoryEntry { DirectoryEntry(name: name, isDirectory: true) }

@MainActor
private func names(_ tree: ProjectTree, _ node: ProjectTreeNode) -> [String]? {
    tree.children(of: node)?.map(\.name)
}

// MARK: - Дерево

@MainActor
@Suite struct ProjectTreeTests {
    private let disk = FakeDirectories()
    private let rules = FakeIgnoreRules()

    private func makeTree(showIgnored: Bool = true) -> ProjectTree {
        ProjectTree(root: RepositoryRoot(path: "/r"), listing: disk, ignore: rules, showIgnored: showIgnored)
    }

    @Test func rootIsNotLoadedUntilAsked() async {
        await disk.set("/r", [file("a.txt")])
        let tree = makeTree()
        #expect(tree.rootNode.name == "r")
        #expect(tree.children(of: tree.rootNode) == nil)
        #expect(await disk.reads.isEmpty)
        #expect(await tree.load(tree.rootNode))
        #expect(names(tree, tree.rootNode) == ["a.txt"])
    }

    @Test func loadsLazilyOnlyRequestedDirectories() async {
        await disk.set("/r", [dir("src"), dir("docs")])
        await disk.set("/r/src", [file("main.swift")])
        let tree = makeTree()
        await tree.load(tree.rootNode)
        #expect(await disk.reads == ["/r"])
        let src = tree.children(of: tree.rootNode)!.first { $0.name == "src" }!
        #expect(src.path == "src")
        #expect(tree.children(of: src) == nil)
        await tree.load(src)
        #expect(names(tree, src) == ["main.swift"])
        #expect(tree.children(of: src)?.first?.path == "src/main.swift")
        // Повторная загрузка уже загруженного каталога диск не читает.
        #expect(await tree.load(src) == false)
        #expect(await disk.reads == ["/r", "/r/src"])
    }

    @Test func hidesGitDirectoryAtAnyLevel() async {
        await disk.set("/r", [dir(".git"), file(".gitignore"), dir("sub")])
        await disk.set("/r/sub", [file(".git"), file("x")])
        let tree = makeTree()
        await tree.load(tree.rootNode)
        #expect(names(tree, tree.rootNode) == ["sub", ".gitignore"])
        await tree.load(tree.children(of: tree.rootNode)![0])
        #expect(names(tree, tree.children(of: tree.rootNode)![0]) == ["x"])
    }

    @Test func sortsDirectoriesFirstThenNameIgnoringCase() async {
        await disk.set("/r", [file("b.txt"), dir("Zeta"), file("A.txt"), dir("alpha"), file("a.txt")])
        let tree = makeTree()
        await tree.load(tree.rootNode)
        #expect(names(tree, tree.rootNode) == ["alpha", "Zeta", "A.txt", "a.txt", "b.txt"])
    }

    @Test func marksIgnoredAndHidesThemOnRequest() async {
        await disk.set("/r", [dir("build"), file("app.log"), file("main.swift")])
        await rules.set(["build/", "app.log"])
        let tree = makeTree()
        await tree.load(tree.rootNode)
        let children = tree.children(of: tree.rootNode)!
        #expect(children.map(\.isIgnored) == [true, true, false])
        // Каталог проверяется с `/` на конце: шаблон `build/` подходит только к каталогу.
        #expect(await rules.calls == [["app.log", "build/", "main.swift"]])
        tree.showIgnored = false
        #expect(names(tree, tree.rootNode) == ["main.swift"])
    }

    @Test func contentOfIgnoredDirectoryIsIgnoredWithoutAskingRules() async {
        await disk.set("/r", [dir("node_modules")])
        await disk.set("/r/node_modules", [dir("left-pad"), file("index.js")])
        await rules.set(["node_modules/"])
        let tree = makeTree()
        await tree.load(tree.rootNode)
        let modules = tree.children(of: tree.rootNode)![0]
        await tree.load(modules)
        #expect(tree.children(of: modules)!.allSatisfy { $0.isIgnored })
        #expect(await rules.calls.count == 1)
    }

    @Test func symlinkedDirectoryIsCheckedWithoutSlashAndItsContentIsNot() async {
        await disk.set("/r", [DirectoryEntry(name: "link", isDirectory: true, isSymbolicLink: true), dir("build")])
        await disk.set("/r/link", [file("a")])
        let tree = makeTree()
        await tree.load(tree.rootNode)
        #expect(await rules.calls == [["build/", "link"]])
        let link = tree.children(of: tree.rootNode)!.first { $0.name == "link" }!
        await tree.load(link)
        #expect(names(tree, link) == ["a"])
        #expect(await rules.calls.count == 1)
    }

    @Test func failedReadKeepsLoadedContent() async {
        await disk.set("/r", [file("a")])
        let tree = makeTree()
        await tree.load(tree.rootNode)
        await disk.set(failing: true)
        #expect(await tree.reload(tree.rootNode) == false)
        #expect(names(tree, tree.rootNode) == ["a"])
    }

    @Test func absolutePaths() async {
        await disk.set("/r", [dir("src")])
        await disk.set("/r/src", [file("a b.swift")])
        let tree = makeTree()
        await tree.load(tree.rootNode)
        let src = tree.children(of: tree.rootNode)![0]
        await tree.load(src)
        #expect(tree.absolutePath(of: tree.rootNode) == "/r")
        #expect(tree.absolutePath(of: tree.children(of: src)![0]) == "/r/src/a b.swift")
    }

    // MARK: Изменения с диска

    @Test func changeReloadsOnlyLoadedParentAndKeepsNodes() async {
        await disk.set("/r", [dir("src"), dir("docs")])
        await disk.set("/r/src", [file("a.swift")])
        let tree = makeTree()
        await tree.load(tree.rootNode)
        let src = tree.children(of: tree.rootNode)!.first { $0.name == "src" }!
        await tree.load(src)
        let a = tree.children(of: src)![0]

        await disk.set("/r/src", [file("a.swift"), file("b.swift")])
        await disk.set("/r/docs", [file("readme.md")])
        let changed = await tree.apply(WorkspaceChange(paths: ["src/b.swift", "docs/readme.md"]))

        #expect(changed.map(\.path) == ["src"])
        #expect(names(tree, src) == ["a.swift", "b.swift"])
        #expect(tree.children(of: src)![0] === a)
        // docs не раскрыт: его содержимое не читается.
        #expect(await disk.reads.contains("/r/docs") == false)
    }

    @Test func unchangedContentReportsNothing() async {
        await disk.set("/r", [file("a.swift")])
        let tree = makeTree()
        await tree.load(tree.rootNode)
        #expect(await tree.apply(WorkspaceChange(paths: ["a.swift"])).isEmpty)
    }

    @Test func deletedDirectoryIsDroppedAndNotReread() async {
        await disk.set("/r", [dir("old")])
        await disk.set("/r/old", [file("x")])
        let tree = makeTree()
        await tree.load(tree.rootNode)
        await tree.load(tree.children(of: tree.rootNode)![0])
        await disk.set("/r", [])
        await disk.set("/r/old", [])
        let readsBefore = await disk.reads.count
        let changed = await tree.apply(WorkspaceChange(paths: ["old/"]))
        #expect(changed.map(\.path) == [""])
        #expect(names(tree, tree.rootNode) == [])
        #expect(await disk.reads.count == readsBefore + 1)
    }

    @Test func directoryEventReloadsTheDirectoryItselfWhenLoaded() async {
        await disk.set("/r", [dir("src")])
        await disk.set("/r/src", [file("a")])
        let tree = makeTree()
        await tree.load(tree.rootNode)
        let src = tree.children(of: tree.rootNode)![0]
        await tree.load(src)
        await disk.set("/r/src", [file("a"), file("b")])
        let changed = await tree.apply(WorkspaceChange(paths: ["src/"]))
        #expect(changed.map(\.path) == ["src"])
    }

    @Test func fileTurningIntoDirectoryGetsNewNode() async {
        await disk.set("/r", [file("x")])
        let tree = makeTree()
        await tree.load(tree.rootNode)
        let old = tree.children(of: tree.rootNode)![0]
        await disk.set("/r", [dir("x")])
        #expect(await tree.apply(WorkspaceChange(paths: ["x"])).count == 1)
        let new = tree.children(of: tree.rootNode)![0]
        #expect(new !== old)
        #expect(new.isDirectory)
    }

    @Test func gitignoreChangeRechecksAllLoadedDirectories() async {
        await disk.set("/r", [file(".gitignore"), dir("src")])
        await disk.set("/r/src", [file("gen.swift")])
        let tree = makeTree()
        await tree.load(tree.rootNode)
        let src = tree.children(of: tree.rootNode)!.first { $0.name == "src" }!
        await tree.load(src)
        await rules.set(["src/gen.swift"])
        let changed = await tree.apply(WorkspaceChange(paths: [".gitignore"]))
        #expect(changed.map(\.path) == ["src"])
        #expect(tree.children(of: src)![0].isIgnored)
    }

    @Test func directoryBecomingIgnoredPropagatesToLoadedChildren() async {
        await disk.set("/r", [dir("out")])
        await disk.set("/r/out", [file("a.o")])
        let tree = makeTree()
        await tree.load(tree.rootNode)
        let out = tree.children(of: tree.rootNode)![0]
        await tree.load(out)
        await rules.set(["out/"])
        let changed = await tree.apply(WorkspaceChange(requiresRescan: true))
        #expect(Set(changed.map(\.path)) == ["", "out"])
        #expect(tree.children(of: out)![0].isIgnored)
    }

    @Test func concurrentLoadsReadOnce() async {
        await disk.set("/r", [file("a")])
        let tree = makeTree()
        async let first = tree.load(tree.rootNode)
        async let second = tree.load(tree.rootNode)
        _ = await (first, second)
        #expect(await disk.reads == ["/r"])
    }
}

// MARK: - Статусы

@Suite struct FileStatusMapTests {
    private func status(_ entries: [StatusEntry]) -> WorkingTreeStatus {
        WorkingTreeStatus(branch: BranchStatus(name: "main"), entries: entries)
    }

    @Test func mapsEntriesToTreeStatus() {
        let map = FileStatusMap(status([
            StatusEntry(path: "m.swift", workTree: .modified),
            StatusEntry(path: "s.swift", index: .modified),
            StatusEntry(path: "new.swift", index: .added, workTree: .modified),
            StatusEntry(path: "u.swift", kind: .untracked),
            StatusEntry(path: "r.swift", originalPath: "old.swift", index: .renamed),
            StatusEntry(path: "c.swift", kind: .conflicted(.bothModified)),
            StatusEntry(path: "d.swift", workTree: .deleted),
            StatusEntry(path: "build/", kind: .ignored),
        ]))
        #expect(map.status(of: "m.swift", isDirectory: false) == .modified)
        #expect(map.status(of: "s.swift", isDirectory: false) == .modified)
        #expect(map.status(of: "new.swift", isDirectory: false) == .added)
        #expect(map.status(of: "u.swift", isDirectory: false) == .untracked)
        #expect(map.status(of: "r.swift", isDirectory: false) == .renamed)
        #expect(map.status(of: "c.swift", isDirectory: false) == .conflicted)
        #expect(map.status(of: "d.swift", isDirectory: false) == .deleted)
        #expect(map.status(of: "build", isDirectory: true) == .ignored)
        #expect(map.status(of: "other.swift", isDirectory: false) == .unchanged)
    }

    @Test func directoriesWithChangesAreModified() {
        let map = FileStatusMap(status([
            StatusEntry(path: "a/b/c.swift", workTree: .modified),
            StatusEntry(path: "x/ignored.log", kind: .ignored),
        ]))
        #expect(map.status(of: "a", isDirectory: true) == .modified)
        #expect(map.status(of: "a/b", isDirectory: true) == .modified)
        #expect(map.status(of: "a/b", isDirectory: false) == .unchanged)
        #expect(map.status(of: "x", isDirectory: true) == .unchanged)
    }

    @Test func noStatusMeansUnchanged() {
        #expect(FileStatusMap(nil).status(of: "a", isDirectory: true) == .unchanged)
    }
}

// MARK: - Select Opened File (reveal)

@MainActor
@Suite struct ProjectTreeRevealTests {
    private let disk = FakeDirectories()
    private let rules = FakeIgnoreRules()

    private func makeTree(showIgnored: Bool = true) -> ProjectTree {
        ProjectTree(root: RepositoryRoot(path: "/r"), listing: disk, ignore: rules, showIgnored: showIgnored)
    }

    private func populate() async {
        await disk.set("/r", [dir("src"), file("README.md")])
        await disk.set("/r/src", [dir("ui"), file("main.swift")])
        await disk.set("/r/src/ui", [file("View.swift")])
    }

    @Test func revealsNestedFileAndListsAncestorsRootFirst() async {
        await populate()
        let tree = makeTree()
        let result = await tree.reveal("src/ui/View.swift")
        #expect(result?.node.path == "src/ui/View.swift")
        #expect(result?.isExact == true)
        #expect(result?.expand.map(\.path) == ["", "src", "src/ui"])
        // Каталоги вдоль пути загружены, посторонние — нет.
        #expect(tree.loadedNode(at: "src/ui") != nil)
    }

    @Test func rootLevelFileExpandsOnlyRoot() async {
        await populate()
        let result = await makeTree().reveal("README.md")
        #expect(result?.node.name == "README.md")
        #expect(result?.expand.map(\.path) == [""])
    }

    @Test func missingFileSelectsNearestExistingAncestor() async {
        await populate()
        let result = await makeTree().reveal("src/ui/Gone.swift")
        #expect(result?.node.path == "src/ui")
        #expect(result?.isExact == false)
        #expect(result?.expand.map(\.path) == ["", "src"])
    }

    @Test func missingTopLevelDirectorySelectsRoot() async {
        await populate()
        let result = await makeTree().reveal("nope/deep/file.txt")
        #expect(result?.node.isRoot == true)
        #expect(result?.isExact == false)
        #expect(result?.expand.isEmpty == true)
    }

    @Test func hiddenIgnoredFileFallsBackToVisibleParent() async {
        await disk.set("/r", [dir("build"), file("a.txt")])
        await disk.set("/r/build", [file("out.o")])
        await rules.set(["build/"])
        let tree = makeTree(showIgnored: false)
        let result = await tree.reveal("build/out.o")
        #expect(result?.node.isRoot == true)
        #expect(result?.isExact == false)
        // Показ игнорируемых возвращает точное совпадение.
        tree.showIgnored = true
        let shown = await tree.reveal("build/out.o")
        #expect(shown?.node.path == "build/out.o" && shown?.isExact == true)
    }

    @Test func pathThroughFileStopsAtFile() async {
        await populate()
        let result = await makeTree().reveal("README.md/sub/x")
        #expect(result?.node.path == "README.md")
        #expect(result?.isExact == false)
    }

    @Test func emptyOrEscapingPathsHaveNoTarget() async {
        await populate()
        let tree = makeTree()
        #expect(await tree.reveal("") == nil)
        #expect(await tree.reveal("../etc/passwd") == nil)
        #expect(await tree.reveal("src/../README.md") == nil)
    }
}

