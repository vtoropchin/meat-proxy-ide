@testable import Core
import Synchronization
import Testing

// MARK: - Фейки портов

/// Наблюдение, которым тест управляет вручную: `send` доставляет пачку.
private final class FakeWatching: FileSystemWatching, Sendable {
    private struct State {
        var continuation: AsyncStream<[FileSystemEvent]>.Continuation?
        var watchedPaths: [String] = []
    }
    private let state = Mutex(State())

    var watchedPaths: [String] { state.withLock { $0.watchedPaths } }

    func events(under paths: [String]) -> AsyncStream<[FileSystemEvent]> {
        let (stream, continuation) = AsyncStream.makeStream(of: [FileSystemEvent].self)
        state.withLock {
            $0.watchedPaths = paths
            $0.continuation = continuation
        }
        return stream
    }

    func send(_ events: [FileSystemEvent]) {
        _ = state.withLock { $0.continuation?.yield(events) }
    }
}

private actor FakeIgnore: IgnoreChecking, MetadataLayoutReading {
    var ignored: Set<RepoPath> = []
    var directories: [String] = ["/r/.git"]
    var calls: [[RepoPath]] = []
    var failing = false

    func set(ignored: Set<RepoPath>) { self.ignored = ignored }
    func set(directories: [String]) { self.directories = directories }
    func set(failing: Bool) { self.failing = failing }

    func ignoredPaths(_ paths: [RepoPath]) async throws -> Set<RepoPath> {
        calls.append(paths.sorted())
        if failing { throw GitError(kind: .commandFailed) }
        return Set(paths.filter { path in
            ignored.contains(path) || ignored.contains { $0.rawValue.hasSuffix("/") && path.rawValue.hasPrefix($0.rawValue) }
        })
    }

    func metadataLayout() async throws -> MetadataLayout { testLayout(directories) }
}

private actor FakeDisk: FileContentReading {
    var files: [String: [UInt8]] = [:]
    var reads = 0

    func write(_ path: String, _ text: String) { files[path] = Array(text.utf8) }
    func remove(_ path: String) { files[path] = nil }

    func contents(atPath path: String) async throws -> [UInt8]? {
        reads += 1
        return files[path]
    }
}

/// Диск, чтение с которого тест может задержать.
private actor GatedDisk: FileContentReading {
    var files: [String: [UInt8]] = [:]
    var held = false
    var gate: CheckedContinuation<Void, Never>?
    var readerWaiting: CheckedContinuation<Void, Never>?
    var waiting = false

    func set(_ path: String, _ text: String) { files[path] = Array(text.utf8) }
    func hold() { held = true }

    func contents(atPath path: String) async throws -> [UInt8]? {
        let value = files[path]
        if held {
            waiting = true
            readerWaiting?.resume()
            readerWaiting = nil
            await withCheckedContinuation { gate = $0 }
        }
        return value
    }

    func waitForReader() async {
        if waiting { return }
        await withCheckedContinuation { readerWaiting = $0 }
    }

    func release() {
        held = false
        gate?.resume()
        gate = nil
    }
}

private actor StatusCounter {
    var calls = 0
    func increment() { calls += 1 }
}

private struct CountingGit: GitClient {
    let counter = StatusCounter()

    func status() async throws -> WorkingTreeStatus {
        await counter.increment()
        return WorkingTreeStatus(branch: BranchStatus(name: "main"), entries: [])
    }
    func inProgressOperation() async throws -> InProgressOperation { .none }
    func diff(_ target: DiffTarget, paths: [RepoPath], contextLines: Int) async throws -> [FileDiff] { [] }
    func content(of path: RepoPath, at version: FileVersion) async throws -> [UInt8] { [] }
    func log(_ query: LogQuery) async throws -> [Commit] { [] }
    func refs() async throws -> [Ref] { [] }
    func remotes() async throws -> [Remote] { [] }
    func stage(_ paths: [RepoPath]) async throws {}
    func unstage(_ paths: [RepoPath]) async throws {}
    func applyToIndex(_ patch: IndexPatch) async throws {}
    func discardWorkingTreeChanges(_ paths: [RepoPath]) async throws {}
    func commit(message: String, options: CommitOptions) async throws -> ObjectID { ObjectID("0") }
    func fetch(_ options: FetchOptions) async throws {}
    func pull(_ options: PullOptions) async throws {}
    func push(_ options: PushOptions) async throws {}
    func checkout(_ target: CheckoutTarget) async throws {}
    func createBranch(_ name: String, startPoint: String?) async throws {}
    func deleteBranch(_ name: String, force: Bool) async throws {}
    func merge(_ revision: String, options: MergeOptions) async throws {}
    func rebase(onto revision: String) async throws {}
    func control(_ operation: InProgressOperation, _ action: OperationControl) async throws {}
    func cherryPick(_ commit: ObjectID, mainline: Int?) async throws {}
    func revert(_ commit: ObjectID, mainline: Int?) async throws {}
}

/// Раскладка как у git (значения — из адаптера, здесь — фиксированные для тестов Core).
private func testLayout(_ directories: [String]) -> MetadataLayout {
    MetadataLayout(
        directories: directories, nestedMarker: ".git",
        noiseSubdirectories: ["objects", "logs", "hooks", "lfs", "worktrees"], nestedContainers: ["modules"],
        noiseRootFiles: ["FETCH_HEAD", "COMMIT_EDITMSG", "ORIG_HEAD"],
        noiseNamePrefixes: ["tmp_"], noiseNameSuffixes: [".lock", ".tmp"])
}

private func event(_ path: String, directory: Bool = false, rescan: Bool = false) -> FileSystemEvent {
    FileSystemEvent(path: path, isDirectory: directory, requiresRescan: rescan)
}

// MARK: - Классификатор

@Suite struct FileEventClassifierTests {
    let classifier = FileEventClassifier(root: "/r", layout: testLayout(["/r/.git", "/wt/.git/worktrees/r", "/wt/.git"]))

    @Test func workingTreePathsAreRelative() {
        let result = classifier.classify([event("/r/a.txt"), event("/r/src/b.swift"), event("/r/build", directory: true)])
        #expect(result.paths == ["a.txt", "src/b.swift", "build/"])
        #expect(!result.gitMetadataChanged && !result.requiresRescan)
    }

    @Test func pathsOutsideRootAreDropped() {
        let result = classifier.classify([event("/other/a.txt"), event("/rr/a.txt"), event("/r")])
        #expect(result.paths.isEmpty)
    }

    @Test func significantGitMetadata() {
        for path in [
            "/r/.git/HEAD", "/r/.git/index", "/r/.git/refs/heads/main", "/r/.git/packed-refs", "/r/.git/MERGE_HEAD",
            "/r/.git/rebase-merge/done", "/r/.git/config", "/r/.git/info/exclude", "/wt/.git/worktrees/r/HEAD",
            "/wt/.git/refs/heads/x",
        ] {
            let result = classifier.classify([event(path)])
            #expect(result.gitMetadataChanged, "\(path)")
            #expect(result.paths.isEmpty, "\(path)")
        }
    }

    @Test func gitNoiseIsIgnored() {
        for path in [
            "/r/.git/objects/ab/cdef", "/r/.git/index.lock", "/r/.git/refs/heads/main.lock", "/r/.git/logs/HEAD",
            "/r/.git/FETCH_HEAD", "/r/.git/COMMIT_EDITMSG", "/r/.git/ORIG_HEAD", "/r/.git/hooks/pre-commit",
            "/r/.git/lfs/tmp/x", "/wt/.git/objects/pack/p.idx", "/r/.git/objects/tmp_obj_123",
        ] {
            let result = classifier.classify([event(path)])
            #expect(!result.gitMetadataChanged, "\(path)")
            #expect(result.paths.isEmpty, "\(path)")
        }
    }

    @Test func nestedRepositoryMetadataIsNotWorkingTree() {
        let result = classifier.classify([event("/r/sub/.git/index"), event("/r/sub/file.txt")])
        #expect(result.paths == ["sub/file.txt"])
        #expect(!result.gitMetadataChanged)
    }

    @Test func rescanFlagPropagates() {
        let result = classifier.classify([event("/r", directory: true, rescan: true)])
        #expect(result.requiresRescan)
    }

    @Test func submoduleAndOtherWorktreeMetadataIsNoise() {
        for path in [
            "/wt/.git/modules/sub/objects/aa", "/wt/.git/modules/sub/FETCH_HEAD", "/wt/.git/modules/a/b/logs/HEAD",
            "/wt/.git/modules/sub/index.lock", "/wt/.git/worktrees/other/HEAD",
        ] {
            #expect(!classifier.classify([event(path)]).gitMetadataChanged, "\(path)")
        }
        // Коммит или checkout в подмодуле меняет его статус в основном репозитории.
        for path in ["/wt/.git/modules/sub/HEAD", "/wt/.git/modules/sub/refs/heads/main", "/wt/.git/modules/sub/index"] {
            #expect(classifier.classify([event(path)]).gitMetadataChanged, "\(path)")
        }
        // Свой каталог связанного worktree стоит раньше общего — он значим.
        #expect(classifier.classify([event("/wt/.git/worktrees/r/index")]).gitMetadataChanged)
    }

    @Test func outsideDirectoriesAreListed() {
        #expect(classifier.directoriesOutsideRoot == ["/wt/.git/worktrees/r", "/wt/.git"])
    }

    @Test func trailingSlashesAreNormalized() {
        let classifier = FileEventClassifier(root: "/r/", layout: testLayout(["/r/.git/"]))
        #expect(classifier.classify([event("/r/a")]).paths == ["a"])
        #expect(classifier.classify([event("/r/.git/HEAD")]).gitMetadataChanged)
    }
}

// MARK: - Наблюдатель

@MainActor
@Suite struct WorkspaceWatcherTests {
    let root = RepositoryRoot(path: "/r")

    @Test func startWatchesRootAndOutsideMetadataDirectories() async throws {
        let watching = FakeWatching()
        let ignore = FakeIgnore()
        await ignore.set(directories: ["/r/.git", "/main/.git/worktrees/r", "/main/.git"])
        let watcher = WorkspaceWatcher(root: root, watching: watching, ignore: ignore, layout: ignore)
        try await watcher.start()
        #expect(watcher.isRunning)
        #expect(watching.watchedPaths == ["/r", "/main/.git/worktrees/r", "/main/.git"])
        watcher.stop()
    }

    @Test func ignoredPathsAreFilteredAndRepositoryRefreshed() async throws {
        let ignore = FakeIgnore()
        await ignore.set(ignored: ["build/"])
        let git = CountingGit()
        let repository = Repository(root: root, git: git)
        let watcher = WorkspaceWatcher(root: root, watching: FakeWatching(), ignore: ignore, layout: ignore, repository: repository)
        let changes = watcher.changes()
        try await watcher.start()

        watcher.enqueue([event("/r/a.txt"), event("/r/build/out.o"), event("/r/build", directory: true)])
        await watcher.idle()

        var iterator = changes.makeAsyncIterator()
        let change = await iterator.next()
        #expect(change?.paths == ["a.txt"])
        #expect(await git.counter.calls == 1)
        #expect(repository.revision == 1)
    }

    @Test func onlyIgnoredOrNoiseChangesDoNotRefresh() async throws {
        let ignore = FakeIgnore()
        await ignore.set(ignored: [".build/"])
        let git = CountingGit()
        let repository = Repository(root: root, git: git)
        let watcher = WorkspaceWatcher(root: root, watching: FakeWatching(), ignore: ignore, layout: ignore, repository: repository)
        try await watcher.start()

        watcher.enqueue([event("/r/.build/x.o"), event("/r/.git/objects/aa/bb"), event("/r/.git/index.lock")])
        await watcher.idle()

        #expect(await git.counter.calls == 0, "собственный шум git и игнорируемые файлы не обновляют статус")
    }

    @Test func gitMetadataChangeRefreshesWithoutPaths() async throws {
        let ignore = FakeIgnore()
        let git = CountingGit()
        let repository = Repository(root: root, git: git)
        let watcher = WorkspaceWatcher(root: root, watching: FakeWatching(), ignore: ignore, layout: ignore, repository: repository)
        try await watcher.start()

        watcher.enqueue([event("/r/.git/HEAD")])
        await watcher.idle()

        #expect(await git.counter.calls == 1)
        #expect(await ignore.calls.isEmpty, "проверка .gitignore не нужна без путей рабочего дерева")
    }

    @Test func burstOfEventsIsCoalesced() async throws {
        let ignore = FakeIgnore()
        let git = CountingGit()
        let repository = Repository(root: root, git: git)
        let watcher = WorkspaceWatcher(root: root, watching: FakeWatching(), ignore: ignore, layout: ignore, repository: repository)
        try await watcher.start()

        // 150 пачек подряд, пока обрабатывается первая: обработка не успевает начаться между ними.
        for index in 0 ..< 150 { watcher.enqueue([event("/r/file\(index).txt")]) }
        await watcher.idle()

        #expect(watcher.processedBatches == 1)
        #expect(await git.counter.calls == 1)
        #expect(await ignore.calls.first?.count == 150)
    }

    @Test func ignoreFailureStillReportsChange() async throws {
        let ignore = FakeIgnore()
        await ignore.set(failing: true)
        let git = CountingGit()
        let repository = Repository(root: root, git: git)
        let watcher = WorkspaceWatcher(root: root, watching: FakeWatching(), ignore: ignore, layout: ignore, repository: repository)
        try await watcher.start()

        watcher.enqueue([event("/r/a.txt")])
        await watcher.idle()

        #expect(await git.counter.calls == 1)
    }

    @Test func streamEventsFlowThroughStart() async throws {
        let watching = FakeWatching()
        let ignore = FakeIgnore()
        let watcher = WorkspaceWatcher(root: root, watching: watching, ignore: ignore, layout: ignore)
        let changes = watcher.changes()
        try await watcher.start()

        watching.send([event("/r/a.txt")])
        var iterator = changes.makeAsyncIterator()
        let change = await iterator.next()
        #expect(change?.paths == ["a.txt"])

        watcher.stop()
        #expect(await iterator.next() == nil, "stop завершает потоки подписчиков")
    }

    @Test func openFilesAreCheckedEvenWhenIgnored() async throws {
        let ignore = FakeIgnore()
        await ignore.set(ignored: [".env"])
        let disk = FakeDisk()
        await disk.write("/r/.env", "A=1")
        let openFiles = OpenFilesMonitor(root: root, reader: disk)
        openFiles.track(".env", diskContent: Array("A=0".utf8))
        let updates = openFiles.updates()
        let watcher = WorkspaceWatcher(root: root, watching: FakeWatching(), ignore: ignore, layout: ignore, openFiles: openFiles)
        try await watcher.start()

        watcher.enqueue([event("/r/.env")])
        await watcher.idle()

        var iterator = updates.makeAsyncIterator()
        #expect(await iterator.next() == .reload(".env", Array("A=1".utf8)))
    }
    @Test func startFailsWithoutLayoutAndCanRetry() async throws {
        let layout = FailingLayout()
        let watcher = WorkspaceWatcher(root: root, watching: FakeWatching(), ignore: FakeIgnore(), layout: layout)
        await #expect(throws: GitError.self) { try await watcher.start() }
        #expect(!watcher.isRunning)
    }

    @Test func concurrentStartWaitsForTheFirst() async throws {
        let watching = FakeWatching()
        let watcher = WorkspaceWatcher(root: root, watching: watching, ignore: FakeIgnore(), layout: FakeIgnore())
        async let first: Void = watcher.start()
        async let second: Void = watcher.start()
        _ = try await (first, second)
        #expect(watcher.isRunning)
        #expect(watching.watchedPaths == ["/r"])

        let failing = WorkspaceWatcher(root: root, watching: FakeWatching(), ignore: FakeIgnore(), layout: FailingLayout())
        let a = Task { try await failing.start() }
        let b = Task { try await failing.start() }
        await #expect(throws: GitError.self) { try await a.value }
        await #expect(throws: GitError.self) { try await b.value }
        #expect(!failing.isRunning)
    }

    @Test func changesArriveAfterRepositoryRefresh() async throws {
        let ignore = FakeIgnore()
        let repository = Repository(root: root, git: CountingGit())
        let watcher = WorkspaceWatcher(root: root, watching: FakeWatching(), ignore: ignore, layout: ignore, repository: repository)
        let changes = watcher.changes()
        try await watcher.start()

        watcher.enqueue([event("/r/a.txt")])
        var iterator = changes.makeAsyncIterator()
        _ = await iterator.next()
        #expect(repository.revision == 1, "подписчик видит уже обновлённый статус")
    }

    @Test func eventsAfterStopAreDropped() async throws {
        let ignore = FakeIgnore()
        let git = CountingGit()
        let repository = Repository(root: root, git: git)
        let watcher = WorkspaceWatcher(root: root, watching: FakeWatching(), ignore: ignore, layout: ignore, repository: repository)
        try await watcher.start()
        watcher.stop()

        watcher.enqueue([event("/r/a.txt")])
        await watcher.idle()
        #expect(await git.counter.calls == 0)
    }
}

private struct FailingLayout: MetadataLayoutReading {
    func metadataLayout() async throws -> MetadataLayout { throw GitError(kind: .notARepository) }
}

// MARK: - Открытые файлы

@MainActor
@Suite struct OpenFilesMonitorTests {
    let root = RepositoryRoot(path: "/r")

    @Test func externalChangeOfCleanFileReloads() async throws {
        let disk = FakeDisk()
        await disk.write("/r/a.txt", "new")
        let monitor = OpenFilesMonitor(root: root, reader: disk)
        monitor.track("a.txt", diskContent: Array("old".utf8))
        let updates = monitor.updates()

        await monitor.process(changed: ["a.txt", "other.txt"], rescanAll: false)

        var iterator = updates.makeAsyncIterator()
        #expect(await iterator.next() == .reload("a.txt", Array("new".utf8)))
        #expect(monitor.conflicts.isEmpty)
        #expect(await disk.reads == 1, "читаются только открытые файлы")
    }

    @Test func ownSaveIsNotAnExternalChange() async throws {
        let disk = FakeDisk()
        let monitor = OpenFilesMonitor(root: root, reader: disk)
        monitor.track("a.txt", diskContent: Array("old".utf8))
        monitor.setUnsavedChanges(true, for: "a.txt")

        monitor.didSave("a.txt", content: Array("mine".utf8))
        await disk.write("/r/a.txt", "mine")
        await monitor.process(changed: ["a.txt"], rescanAll: false)

        #expect(monitor.conflicts.isEmpty)
    }

    @Test func externalChangeWithUnsavedEditsIsConflict() async throws {
        let disk = FakeDisk()
        await disk.write("/r/a.txt", "theirs")
        let monitor = OpenFilesMonitor(root: root, reader: disk)
        monitor.track("a.txt", diskContent: Array("old".utf8))
        monitor.setUnsavedChanges(true, for: "a.txt")

        await monitor.process(changed: ["a.txt"], rescanAll: false)

        #expect(monitor.conflicts == [OpenFileConflict(path: "a.txt", kind: .modified)])
    }

    @Test func resolveReloadPublishesDiskVersion() async throws {
        let disk = FakeDisk()
        await disk.write("/r/a.txt", "theirs")
        let monitor = OpenFilesMonitor(root: root, reader: disk)
        monitor.track("a.txt", diskContent: Array("old".utf8))
        monitor.setUnsavedChanges(true, for: "a.txt")
        let updates = monitor.updates()
        await monitor.process(changed: ["a.txt"], rescanAll: false)

        monitor.resolve("a.txt", .reload)

        var iterator = updates.makeAsyncIterator()
        #expect(await iterator.next() == .reload("a.txt", Array("theirs".utf8)))
        #expect(monitor.conflicts.isEmpty)
        // Тот же файл на диске больше не конфликт.
        await monitor.process(changed: ["a.txt"], rescanAll: false)
        #expect(monitor.conflicts.isEmpty)
    }

    @Test func resolveKeepMineDoesNotPromptAgainForSameDiskVersion() async throws {
        let disk = FakeDisk()
        await disk.write("/r/a.txt", "theirs")
        let monitor = OpenFilesMonitor(root: root, reader: disk)
        monitor.track("a.txt", diskContent: Array("old".utf8))
        monitor.setUnsavedChanges(true, for: "a.txt")
        await monitor.process(changed: ["a.txt"], rescanAll: false)

        monitor.resolve("a.txt", .keepMine)
        #expect(monitor.conflicts.isEmpty)

        await monitor.process(changed: ["a.txt"], rescanAll: false)
        #expect(monitor.conflicts.isEmpty, "та же версия на диске — повторного вопроса нет")

        await disk.write("/r/a.txt", "theirs again")
        await monitor.process(changed: ["a.txt"], rescanAll: false)
        #expect(monitor.conflicts.count == 1, "новое внешнее изменение — снова вопрос")
    }

    @Test func deletionIsReported() async throws {
        let disk = FakeDisk()
        let monitor = OpenFilesMonitor(root: root, reader: disk)
        monitor.track("clean.txt", diskContent: Array("x".utf8))
        monitor.track("dirty.txt", diskContent: Array("y".utf8))
        monitor.setUnsavedChanges(true, for: "dirty.txt")
        let updates = monitor.updates()

        await monitor.process(changed: [], rescanAll: true)

        var iterator = updates.makeAsyncIterator()
        #expect(await iterator.next() == .deleted("clean.txt"))
        #expect(monitor.conflicts == [OpenFileConflict(path: "dirty.txt", kind: .deleted)])
    }

    @Test func diskRevertingToKnownVersionClearsConflict() async throws {
        let disk = FakeDisk()
        await disk.write("/r/a.txt", "theirs")
        let monitor = OpenFilesMonitor(root: root, reader: disk)
        monitor.track("a.txt", diskContent: Array("old".utf8))
        monitor.setUnsavedChanges(true, for: "a.txt")
        await monitor.process(changed: ["a.txt"], rescanAll: false)
        #expect(monitor.conflicts.count == 1)

        await disk.write("/r/a.txt", "old")
        await monitor.process(changed: ["a.txt"], rescanAll: false)
        #expect(monitor.conflicts.isEmpty)
    }

    @Test func untrackDropsConflict() async throws {
        let disk = FakeDisk()
        await disk.write("/r/a.txt", "theirs")
        let monitor = OpenFilesMonitor(root: root, reader: disk)
        monitor.track("a.txt", diskContent: Array("old".utf8))
        monitor.setUnsavedChanges(true, for: "a.txt")
        await monitor.process(changed: ["a.txt"], rescanAll: false)

        monitor.untrack("a.txt")
        #expect(monitor.conflicts.isEmpty)
        #expect(monitor.trackedPaths.isEmpty)
    }

    @Test func staleReadAfterOwnSaveIsDiscarded() async throws {
        let disk = GatedDisk()
        await disk.set("/r/a.txt", "old")
        let monitor = OpenFilesMonitor(root: root, reader: disk)
        monitor.track("a.txt", diskContent: Array("v0".utf8))
        let updates = monitor.updates()
        await disk.hold()

        // Чтение по раннему событию висит и вернёт «old»; тем временем редактор сохраняет.
        let processing = Task { await monitor.process(changed: ["a.txt"], rescanAll: false) }
        await disk.waitForReader()
        monitor.didSave("a.txt", content: Array("saved".utf8))
        await disk.release()
        await processing.value

        let collected = Task { @MainActor () -> OpenFileUpdate? in
            var iterator = updates.makeAsyncIterator()
            return await iterator.next()
        }
        try await Task.sleep(for: .milliseconds(50))
        collected.cancel()
        #expect(await collected.value == nil, "устаревшее чтение не откатывает буфер")
        #expect(monitor.conflicts.isEmpty)
    }

    @Test func directoryChangeChecksOpenFilesInside() async {
        let disk = FakeDisk()
        let monitor = OpenFilesMonitor(root: root, reader: disk)
        monitor.track("src/a.swift", diskContent: Array("a".utf8))
        monitor.track("srcx/b.swift", diskContent: Array("b".utf8))
        let updates = monitor.updates()

        await monitor.process(changed: ["src/"], rescanAll: false)

        var iterator = updates.makeAsyncIterator()
        #expect(await iterator.next() == .deleted("src/a.swift"))
        #expect(await disk.reads == 1, "файлы соседнего каталога с тем же префиксом не читаются")
    }

    @Test func retrackDropsStaleConflict() async {
        let disk = FakeDisk()
        await disk.write("/r/a.txt", "theirs")
        let monitor = OpenFilesMonitor(root: root, reader: disk)
        monitor.track("a.txt", diskContent: Array("old".utf8))
        monitor.setUnsavedChanges(true, for: "a.txt")
        await monitor.process(changed: ["a.txt"], rescanAll: false)
        #expect(monitor.conflicts.count == 1)

        monitor.track("a.txt", diskContent: Array("theirs".utf8))
        #expect(monitor.conflicts.isEmpty)
    }

    @Test func fingerprintDistinguishesContent() {
        #expect(ContentFingerprint(Array("a".utf8)) == ContentFingerprint(Array("a".utf8)))
        #expect(ContentFingerprint(Array("a".utf8)) != ContentFingerprint(Array("b".utf8)))
        #expect(ContentFingerprint([]) != ContentFingerprint([0]))
    }
}
