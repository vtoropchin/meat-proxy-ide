import Core
import Testing

@MainActor
@Suite struct WorkspaceTests {
    let presenter = SpyPresenter()

    func makeWorkspace(
        roots: [String: String] = ["/r/a": "/r/a", "/r/b": "/r/b", "/r/a/sub": "/r/a"],
        store: InMemoryStore = InMemoryStore(),
        cloner: FakeCloner = FakeCloner(), folders: Set<String> = []
    ) -> Workspace {
        workspace(locator: FakeLocator(roots: roots), folders: folders, store: store, cloner: cloner)
    }

    func workspace(
        locator: any RepositoryLocator, folders: Set<String> = [],
        initializer: FakeInitializer = FakeInitializer(), store: InMemoryStore = InMemoryStore(),
        cloner: FakeCloner = FakeCloner(), presenter: SpyPresenter? = nil
    ) -> Workspace {
        Workspace(
            locator: locator, folders: FakeFolders(folders: folders), initializer: initializer,
            cloner: cloner, store: store, presenter: presenter ?? self.presenter)
    }

    @Test func firstLaunchShowsWelcomeWithRecent() async {
        let workspace = makeWorkspace(store: InMemoryStore(recent: [loc("/r/b")]))
        await workspace.start()
        #expect(presenter.events == [.welcome(["/r/b"])])
    }

    // Приёмка: два репозитория в двух окнах.
    @Test func opensTwoRepositoriesInTwoWindows() async {
        let workspace = makeWorkspace()
        await workspace.open(path: "/r/a")
        await workspace.open(path: "/r/b")
        #expect(presenter.shownWindows == ["/r/a", "/r/b"])
        #expect(workspace.openProjects == [loc("/r/a"), loc("/r/b")])
    }

    @Test func reopeningFocusesExistingWindow() async {
        let workspace = makeWorkspace()
        await workspace.open(path: "/r/a")
        await workspace.open(path: "/r/a/sub")
        #expect(presenter.shownWindows == ["/r/a"])
        #expect(presenter.events.last == .focus("/r/a"))
    }

    @Test func folderInsideRepositoryOpensItsRoot() async {
        let workspace = makeWorkspace()
        await workspace.open(path: "/r/a/sub")
        #expect(workspace.openProjects == [loc("/r/a")])
        #expect(workspace.recent.items == [loc("/r/a")])
    }

    @Test func openingHidesWelcome() async {
        let workspace = makeWorkspace()
        await workspace.open(path: "/r/a")
        #expect(presenter.events == [.show("/r/a"), .hideWelcome])
    }

    @Test func gitFailureIsReportedAndFolderIsNotOpenedWithoutGit() async {
        let presenter = SpyPresenter()
        let store = InMemoryStore()
        let workspace = Workspace(
            locator: FailingLocator(), folders: FakeFolders(folders: ["/tmp/broken"]), initializer: FakeInitializer(),
            cloner: FakeCloner(), store: store, presenter: presenter)

        await workspace.open(path: "/tmp/broken")

        #expect(presenter.events == [.error(.repositoryLookupFailed(path: "/tmp/broken", message: "dubious ownership"))])
        #expect(workspace.openProjects.isEmpty)
        #expect(workspace.recent.items.isEmpty)
    }

    @Test func missingFolderIsRejected() async {
        let store = InMemoryStore()
        let workspace = makeWorkspace(store: store)
        await workspace.open(path: "/tmp/plain")
        #expect(presenter.events == [.error(.folderNotFound(path: "/tmp/plain"))])
        #expect(workspace.openProjects.isEmpty)
        #expect(store.recent.isEmpty)
    }

    @Test func folderWithoutGitOpensAsFolderProject() async {
        let store = InMemoryStore()
        let workspace = makeWorkspace(store: store, folders: ["/tmp/plain"])
        await workspace.open(path: "/tmp/plain")
        #expect(presenter.events == [.showFolder("/tmp/plain"), .hideWelcome])
        #expect(workspace.openProjects == [loc("/tmp/plain")])
        #expect(store.recent == [loc("/tmp/plain")])
        #expect(store.open == [loc("/tmp/plain")])
    }

    @Test func folderInsideRepositoryIsNotAFolderProject() async {
        let workspace = makeWorkspace(folders: ["/r/a/sub"])
        await workspace.open(path: "/r/a/sub")
        #expect(presenter.shownWindows == ["/r/a"])
    }

    @Test func folderProjectIsRestoredAsFolderProject() async {
        let store = InMemoryStore(open: [loc("/tmp/plain"), loc("/r/a")])
        let workspace = makeWorkspace(store: store, folders: ["/tmp/plain"])
        await workspace.start()
        #expect(presenter.events.filter { $0 != .hideWelcome } == [.showFolder("/tmp/plain"), .show("/r/a")])
    }

    @Test func initializeRepositoryReplacesTheWindow() async {
        let locator = MutableLocator()
        let initializer = FakeInitializer()
        let workspace = workspace(
            locator: InitializingLocator(base: locator, initializer: initializer), folders: ["/p"],
            initializer: initializer)
        await workspace.open(path: "/p")
        await workspace.initializeRepository(in: loc("/p"))
        #expect(initializer.calls == [loc("/p")])
        #expect(presenter.events == [.showFolder("/p"), .hideWelcome, .prepareInit("/p"), .replace("/p")])
    }

    @Test func initializeFailureIsReportedAndKeepsTheWindow() async {
        let initializer = FakeInitializer()
        initializer.failure = RepositoryInitFailure(message: "no permission")
        let workspace = workspace(locator: FakeLocator(roots: [:]), folders: ["/p"], initializer: initializer)
        await workspace.open(path: "/p")
        await workspace.initializeRepository(in: loc("/p"))
        #expect(presenter.events == [
            .showFolder("/p"), .hideWelcome, .prepareInit("/p"), .error(.initFailed(path: "/p", message: "no permission")),
        ])
    }

    @Test func initializeIsSkippedWhenEditsCannotBeSaved() async {
        let initializer = FakeInitializer()
        let workspace = workspace(locator: FakeLocator(roots: [:]), folders: ["/p"], initializer: initializer)
        await workspace.open(path: "/p")
        presenter.canInitialize = false
        await workspace.initializeRepository(in: loc("/p"))
        #expect(initializer.calls.isEmpty)
        #expect(presenter.events.last == .prepareInit("/p"))
    }

    @Test func repositoryCreatedOutsideIsPickedUpWithoutSecondInit() async {
        let locator = MutableLocator()
        let initializer = FakeInitializer()
        let workspace = workspace(locator: locator, folders: ["/p"], initializer: initializer)
        await workspace.open(path: "/p")
        locator.roots = ["/p": "/p"]
        await workspace.initializeRepository(in: loc("/p"))
        #expect(initializer.calls.isEmpty)
        #expect(presenter.events.last == .replace("/p"))
    }

    @Test func initializeThatLeavesNoRepositoryIsReported() async {
        let workspace = workspace(locator: FakeLocator(roots: [:]), folders: ["/p"])
        await workspace.open(path: "/p")
        await workspace.initializeRepository(in: loc("/p"))
        guard case .error(.initFailed(path: "/p", message: _))? = presenter.events.last else {
            Issue.record("expected initFailed, got \(presenter.events)")
            return
        }
    }

    @Test func initializeIgnoresProjectsThatAreNotOpen() async {
        let initializer = FakeInitializer()
        let workspace = workspace(locator: FakeLocator(roots: [:]), folders: ["/p"], initializer: initializer)
        await workspace.initializeRepository(in: loc("/p"))
        #expect(presenter.events.isEmpty)
        #expect(initializer.calls.isEmpty)
    }

    @Test func vanishedRecentProjectIsDroppedFromList() async {
        let store = InMemoryStore(recent: [loc("/gone"), loc("/r/a")])
        let workspace = makeWorkspace(store: store)
        await workspace.open(path: "/gone")
        #expect(store.recent == [loc("/r/a")])
        #expect(presenter.events == [.welcome(["/r/a"]), .error(.folderNotFound(path: "/gone"))])
    }

    // Приёмка: недавние сохраняются между запусками.
    @Test func recentSurvivesRestart() async {
        let store = InMemoryStore()
        let first = makeWorkspace(store: store)
        await first.open(path: "/r/a")
        await first.open(path: "/r/b")

        let second = makeWorkspace(store: store)
        #expect(second.recent.items == [loc("/r/b"), loc("/r/a")])
    }

    @Test func openWindowsAreRestoredAfterQuit() async {
        let store = InMemoryStore()
        let first = makeWorkspace(store: store)
        await first.open(path: "/r/a")
        await first.open(path: "/r/b")
        first.prepareForTermination()
        // Выход закрывает окна — это не закрытие проектов.
        first.projectWindowClosed(loc("/r/a"))
        first.projectWindowClosed(loc("/r/b"))

        let restartPresenter = SpyPresenter()
        let second = workspace(
            locator: FakeLocator(roots: ["/r/a": "/r/a", "/r/b": "/r/b"]), store: store, presenter: restartPresenter)
        await second.start()
        #expect(restartPresenter.shownWindows == ["/r/a", "/r/b"])
        #expect(!restartPresenter.events.contains(.welcome([])))
    }

    @Test func restoreSkipsVanishedProjectsAndDoesNotReorderRecent() async {
        let store = InMemoryStore(recent: [loc("/r/b"), loc("/r/a")], open: [loc("/gone"), loc("/r/a")])
        let workspace = makeWorkspace(store: store)
        await workspace.start()
        #expect(presenter.shownWindows == ["/r/a"])
        #expect(store.open == [loc("/r/a")])
        #expect(store.recent == [loc("/r/b"), loc("/r/a")])
    }

    @Test func closingLastProjectShowsWelcome() async {
        let store = InMemoryStore()
        let workspace = makeWorkspace(store: store)
        await workspace.open(path: "/r/a")
        await workspace.open(path: "/r/b")
        workspace.projectWindowClosed(loc("/r/a"))
        #expect(presenter.events.last == .hideWelcome)
        workspace.projectWindowClosed(loc("/r/b"))
        #expect(presenter.events.last == .welcome(["/r/b", "/r/a"]))
        #expect(store.open.isEmpty)
    }

    @Test func removeFromRecentPersistsAndRefreshesWelcome() async {
        let store = InMemoryStore(recent: [loc("/r/a"), loc("/r/b")])
        let workspace = makeWorkspace(store: store)
        workspace.removeFromRecent(loc("/r/a"))
        #expect(store.recent == [loc("/r/b")])
        #expect(presenter.events == [.welcome(["/r/b"])])
    }

    @Test func cloneOpensTheClone() async {
        let cloner = FakeCloner()
        let workspace = makeWorkspace(roots: ["/src/repo": "/src/repo"], cloner: cloner)
        await workspace.clone(CloneRequest(remoteURL: "https://example.com/o/repo.git", parentDirectory: "/src"))
        #expect(cloner.calls.map(\.destination) == [loc("/src/repo")])
        #expect(workspace.openProjects == [loc("/src/repo")])
        // Индикатор гаснет до открытия клона, и Welcome прячется после него.
        #expect(presenter.events == [.cloneProgress(true), .cloneProgress(false), .show("/src/repo"), .hideWelcome])
    }

    @Test func cloneFailureIsReported() async {
        let cloner = FakeCloner()
        cloner.failure = CloneFailure(message: "auth failed")
        let workspace = makeWorkspace(cloner: cloner)
        await workspace.clone(CloneRequest(remoteURL: "https://example.com/o/repo", parentDirectory: "/src"))
        #expect(presenter.events == [
            .cloneProgress(true), .cloneProgress(false),
            .error(.cloneFailed(url: "https://example.com/o/repo", message: "auth failed")),
        ])
        #expect(workspace.openProjects.isEmpty)
    }

    @Test func invalidCloneURLIsRejectedWithoutCloning() async {
        let cloner = FakeCloner()
        let workspace = makeWorkspace(cloner: cloner)
        await workspace.clone(CloneRequest(remoteURL: "  ", parentDirectory: "/src"))
        #expect(cloner.calls.isEmpty)
        #expect(presenter.events == [.error(.invalidCloneURL(""))])
    }

    @Test func quitDuringRestoreKeepsSavedProjects() async {
        let store = InMemoryStore(open: [loc("/r/a"), loc("/r/b")])
        let locator = GatedLocator(roots: ["/r/a": "/r/a", "/r/b": "/r/b"], gatedPath: "/r/b")
        let workspace = workspace(locator: locator, store: store)
        let restore = Task { await workspace.start() }
        await locator.waitUntilGated()
        workspace.prepareForTermination()
        await locator.release()
        await restore.value
        #expect(store.open == [loc("/r/a"), loc("/r/b")])
    }
}

/// Локатор, который начинает видеть репозиторий после вызова `git init`.
private struct FailingLocator: RepositoryLocator {
    func repositoryRoot(containing path: String) async throws(RepositoryLookupFailure) -> ProjectLocation? {
        throw RepositoryLookupFailure(message: "dubious ownership")
    }
}

private struct InitializingLocator: RepositoryLocator {
    let base: MutableLocator
    let initializer: FakeInitializer

    func repositoryRoot(containing path: String) async throws(RepositoryLookupFailure) -> ProjectLocation? {
        if initializer.calls.contains(ProjectLocation(path: path)) { return ProjectLocation(path: path) }
        return try await base.repositoryRoot(containing: path)
    }
}
