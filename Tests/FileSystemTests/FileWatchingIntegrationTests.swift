@testable import Core
import FileSystem
import Foundation
import Git
import Testing

/// Временный репозиторий с изолированной конфигурацией git (как в GitTests).
private struct Sandbox {
    let base: URL
    let url: URL
    let environment: GitEnvironment

    init() throws {
        let temporary = FileManager.default.temporaryDirectory
            .appendingPathComponent("meatproxyide-fsev-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
        // realpath: FSEvents и git сообщают /private/var, а не /var.
        let real = realpath(temporary.path, nil)!
        base = URL(fileURLWithPath: String(cString: real))
        free(real)
        try """
            [user]
            \tname = Test User
            \temail = test@example.com
            [init]
            \tdefaultBranch = main
            [commit]
            \tgpgsign = false
            """.write(to: base.appendingPathComponent(".gitconfig-test"), atomically: true, encoding: .utf8)
        url = base.appendingPathComponent("repo")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        environment = .inherited(overrides: Self.overrides(base))
        try git(["init", "-q"])
    }

    static func overrides(_ base: URL) -> [String: String] {
        ["GIT_CONFIG_GLOBAL": base.appendingPathComponent(".gitconfig-test").path, "GIT_CONFIG_NOSYSTEM": "1", "HOME": base.path]
    }

    var root: RepositoryRoot { RepositoryRoot(path: url.path) }
    var client: GitRepositoryClient { GitRepositoryClient(root: root, environment: environment) }

    @discardableResult
    func git(_ arguments: [String], in directory: URL? = nil) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = arguments
        process.currentDirectoryURL = directory ?? url
        process.environment = ProcessInfo.processInfo.environment.merging(Self.overrides(base)) { _, new in new }
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let output = String(decoding: data, as: UTF8.self)
        guard process.terminationStatus == 0 else { throw SandboxError(output: output) }
        return output
    }

    func write(_ path: String, _ text: String) throws {
        let file = url.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
    }

    func remove() { try? FileManager.default.removeItem(at: base) }
}

private struct SandboxError: Error { let output: String }

/// Ждать условия, не дольше `timeout`; возвращает затраченное время или nil по тайм-ауту.
@MainActor
private func waitFor(timeout: Duration = .seconds(5), _ condition: @MainActor () async -> Bool) async -> Duration? {
    let clock = ContinuousClock()
    let start = clock.now
    while clock.now - start < timeout {
        if await condition() { return clock.now - start }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return nil
}

private func untracked(_ status: WorkingTreeStatus?) -> Set<String> {
    Set((status?.entries ?? []).filter { $0.kind == .untracked }.map(\.path.rawValue))
}

@Suite(.serialized) struct GitIgnoreCheckerTests {
    @Test func ignoredPathsFollowGitRules() async throws {
        let sandbox = try Sandbox()
        defer { sandbox.remove() }
        try sandbox.write(".gitignore", "build/\n*.log\n!keep.log\n")
        try sandbox.write("tracked.log", "x")
        try sandbox.git(["add", "-f", "tracked.log", ".gitignore"])
        try sandbox.git(["commit", "-qm", "init"])

        let ignored = try await sandbox.client.ignoredPaths([
            "build/", "build/out.o", "a.log", "keep.log", "tracked.log", "src/main.swift", "имя с пробелом.log",
        ])
        #expect(ignored == ["build/", "build/out.o", "a.log", "имя с пробелом.log"])
        #expect(try await sandbox.client.ignoredPaths(["src/main.swift"]).isEmpty)
        #expect(try await sandbox.client.ignoredPaths([]).isEmpty)
    }

    @Test func pathspecMagicNamesAreCheckedLiterally() async throws {
        let sandbox = try Sandbox()
        defer { sandbox.remove() }
        try sandbox.write(".gitignore", "*.log\n:!draft\n")
        let ignored = try await sandbox.client.ignoredPaths([":!draft", ":/a.log", ":^x", "build.log", "b.txt"])
        #expect(ignored == [":!draft", ":/a.log", "build.log"])
    }

    @Test func submodulePathsDoNotBreakTheBatch() async throws {
        let sandbox = try Sandbox()
        defer { sandbox.remove() }
        let library = sandbox.base.appendingPathComponent("lib")
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
        try sandbox.git(["init", "-q"], in: library)
        try Data("x".utf8).write(to: library.appendingPathComponent("f.txt"))
        try sandbox.git(["add", "f.txt"], in: library)
        try sandbox.git(["commit", "-qm", "lib"], in: library)
        try sandbox.write(".gitignore", "build/\n")
        try sandbox.git(["-c", "protocol.file.allow=always", "submodule", "add", "-q", library.path, "sub"])
        try sandbox.git(["commit", "-qm", "sub"])

        let ignored = try await sandbox.client.ignoredPaths(["sub/f.txt", "sub/new.txt", "build/out.o", "a.txt"])
        #expect(ignored == ["build/out.o"])
    }

    @Test func metadataDirectoriesOfLinkedWorktree() async throws {
        let sandbox = try Sandbox()
        defer { sandbox.remove() }
        try sandbox.write("a.txt", "a")
        try sandbox.git(["add", "a.txt"])
        try sandbox.git(["commit", "-qm", "init"])
        #expect(try await sandbox.client.metadataLayout().directories == [sandbox.url.path + "/.git"])

        let linked = sandbox.base.appendingPathComponent("linked")
        try sandbox.git(["worktree", "add", "-q", linked.path])
        let client = GitRepositoryClient(root: RepositoryRoot(path: linked.path), environment: sandbox.environment)
        #expect(try await client.metadataLayout().directories == [
            sandbox.url.path + "/.git/worktrees/linked", sandbox.url.path + "/.git",
        ])
    }
}

@MainActor
@Suite(.serialized) struct FileWatchingIntegrationTests {
    @Test func fsEventsDeliversFileEventsUntilCancelled() async throws {
        let sandbox = try Sandbox()
        defer { sandbox.remove() }
        let stream = FSEventsWatcher(latency: .milliseconds(20)).events(under: [sandbox.url.path])
        let collector = Task { () -> [FileSystemEvent] in
            var seen: [FileSystemEvent] = []
            for await batch in stream {
                seen.append(contentsOf: batch)
                if seen.contains(where: { $0.path.hasSuffix("/hello.txt") }) { break }
            }
            return seen
        }
        try await Task.sleep(for: .milliseconds(200))  // поток FSEvents запущен
        try sandbox.write("hello.txt", "hi")
        let timeout = Task { try await Task.sleep(for: .seconds(5)); collector.cancel() }
        let events = await collector.value
        timeout.cancel()
        let hello = events.first { $0.path == sandbox.url.path + "/hello.txt" }
        #expect(hello != nil)
        #expect(hello?.isDirectory == false)
    }

    /// Приёмка: изменения агента в 100+ файлах отражаются в модели меньше чем за секунду,
    /// игнорируемые файлы не попадают в изменения, после затишья обновления прекращаются.
    @Test func hundredsOfFilesAreReflectedUnderOneSecondWithoutLoops() async throws {
        let sandbox = try Sandbox()
        defer { sandbox.remove() }
        try sandbox.write(".gitignore", "build/\n")
        try sandbox.git(["add", ".gitignore"])
        try sandbox.git(["commit", "-qm", "init"])

        let client = sandbox.client
        let repository = Repository(root: sandbox.root, git: client)
        await repository.refresh()
        let watcher = WorkspaceWatcher(
            root: sandbox.root, watching: FSEventsWatcher(), ignore: client, layout: client, repository: repository)
        let changes = watcher.changes()
        let collected = Task { @MainActor () -> Set<RepoPath> in
            var paths: Set<RepoPath> = []
            for await change in changes { paths.formUnion(change.paths) }
            return paths
        }
        try await watcher.start()
        try await Task.sleep(for: .milliseconds(200))

        let expected = Set((0 ..< 150).map { "src/file\($0).swift" })
        let clock = ContinuousClock()
        let started = clock.now
        for path in expected { try sandbox.write(path, "let x = 1\n") }
        for index in 0 ..< 50 { try sandbox.write("build/out\(index).o", "obj") }
        let writing = clock.now - started

        let reflected = await waitFor { untracked(repository.status).isSuperset(of: expected) }
        print("FSEV-AC: 150 files reflected in \(String(describing: reflected.map { $0 + writing })) (writing \(writing))")
        let elapsed = reflected.map { $0 + writing }
        #expect(elapsed != nil)
        #expect((elapsed ?? .seconds(99)) < .seconds(1), "отражено за \(String(describing: elapsed))")
        #expect(untracked(repository.status).allSatisfy { !$0.hasPrefix("build/") })

        // Затишье: собственные чтения git не порождают новых пачек.
        try await Task.sleep(for: .milliseconds(600))
        let batches = watcher.processedBatches
        let revision = repository.revision
        print("FSEV-AC: batches \(batches), revision \(revision)")
        try await Task.sleep(for: .seconds(1))
        #expect(watcher.processedBatches == batches, "нет цикла обновлений")
        #expect(repository.revision == revision)
        #expect(batches <= 10, "сотни файлов склеены в несколько пачек: \(batches)")

        watcher.stop()
        let paths = await collected.value
        let expectedPaths: Set<RepoPath> = Set(expected.map { RepoPath($0) })
        #expect(paths.isSuperset(of: expectedPaths))
        #expect(paths.allSatisfy { !$0.rawValue.hasPrefix("build") })
    }

    @Test func ownCommitSettlesWithoutLoop() async throws {
        let sandbox = try Sandbox()
        defer { sandbox.remove() }
        try sandbox.write("a.txt", "a")
        try sandbox.git(["add", "a.txt"])
        try sandbox.git(["commit", "-qm", "init"])

        let client = sandbox.client
        let repository = Repository(root: sandbox.root, git: client)
        let watcher = WorkspaceWatcher(
            root: sandbox.root, watching: FSEventsWatcher(), ignore: client, layout: client, repository: repository)
        try await watcher.start()
        try await Task.sleep(for: .milliseconds(200))

        try sandbox.write("a.txt", "b")
        try await repository.stage(["a.txt"])
        try await repository.commit(message: "change")
        // Внешний коммит из терминала тоже должен отразиться.
        try sandbox.write("b.txt", "b")
        try sandbox.git(["add", "b.txt"])
        try sandbox.git(["commit", "-qm", "external"])
        #expect(await waitFor { repository.status?.entries.isEmpty == true && repository.revision > 2 } != nil)

        try await Task.sleep(for: .milliseconds(600))
        let batches = watcher.processedBatches
        try await Task.sleep(for: .seconds(1))
        #expect(watcher.processedBatches == batches, "нет цикла обновлений после коммита")
        watcher.stop()
    }

    @Test func openFileReloadsOnExternalChangeButNotOnOwnSave() async throws {
        let sandbox = try Sandbox()
        defer { sandbox.remove() }
        try sandbox.write("doc.txt", "v1")
        let openFiles = OpenFilesMonitor(root: sandbox.root, reader: DiskFileReader())
        openFiles.track("doc.txt", diskContent: Array("v1".utf8))
        let updates = openFiles.updates()
        let received = Task { @MainActor () -> [OpenFileUpdate] in
            var all: [OpenFileUpdate] = []
            for await update in updates {
                all.append(update)
                if all.count == 1 { break }
            }
            return all
        }
        let watcher = WorkspaceWatcher(
            root: sandbox.root, watching: FSEventsWatcher(), ignore: sandbox.client, layout: sandbox.client, openFiles: openFiles)
        try await watcher.start()
        try await Task.sleep(for: .milliseconds(200))

        // Своя запись: отпечаток запомнен до записи — ни обновления, ни конфликта.
        openFiles.didSave("doc.txt", content: Array("mine".utf8))
        try sandbox.write("doc.txt", "mine")
        try await Task.sleep(for: .milliseconds(500))
        #expect(openFiles.conflicts.isEmpty)

        // Внешняя запись при несохранённых правках — конфликт.
        openFiles.setUnsavedChanges(true, for: "doc.txt")
        try sandbox.write("doc.txt", "theirs")
        #expect(await waitFor { openFiles.conflicts == [OpenFileConflict(path: "doc.txt", kind: .modified)] } != nil)
        openFiles.resolve("doc.txt", .reload)

        let timeout = Task { try await Task.sleep(for: .seconds(5)); received.cancel() }
        let all = await received.value
        timeout.cancel()
        #expect(all == [.reload("doc.txt", Array("theirs".utf8))], "своя запись не дала reload")
        watcher.stop()
    }

    /// Переименование каталога сообщает только о каталоге: открытый файл внутри всё равно
    /// получает указание (файла по старому пути больше нет).
    @Test func renamedDirectoryReportsOpenFileDeleted() async throws {
        let sandbox = try Sandbox()
        defer { sandbox.remove() }
        try sandbox.write("src/a.swift", "a")
        let openFiles = OpenFilesMonitor(root: sandbox.root, reader: DiskFileReader())
        openFiles.track("src/a.swift", diskContent: Array("a".utf8))
        let updates = openFiles.updates()
        let received = Task { @MainActor () -> OpenFileUpdate? in
            var iterator = updates.makeAsyncIterator()
            return await iterator.next()
        }
        let watcher = WorkspaceWatcher(
            root: sandbox.root, watching: FSEventsWatcher(), ignore: sandbox.client, layout: sandbox.client,
            openFiles: openFiles)
        try await watcher.start()
        try await Task.sleep(for: .milliseconds(200))

        try FileManager.default.moveItem(at: sandbox.url.appendingPathComponent("src"), to: sandbox.url.appendingPathComponent("src2"))

        let timeout = Task { try await Task.sleep(for: .seconds(5)); received.cancel() }
        let update = await received.value
        timeout.cancel()
        #expect(update == .deleted("src/a.swift"))
        watcher.stop()
    }

    /// Коммит внутри подмодуля пишет только в .git/modules/<имя>: статус подмодуля в
    /// основном репозитории всё равно обновляется.
    @Test func commitInsideSubmoduleRefreshesSuperproject() async throws {
        let sandbox = try Sandbox()
        defer { sandbox.remove() }
        let library = sandbox.base.appendingPathComponent("lib")
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
        try sandbox.git(["init", "-q"], in: library)
        try Data("x".utf8).write(to: library.appendingPathComponent("f.txt"))
        try sandbox.git(["add", "f.txt"], in: library)
        try sandbox.git(["commit", "-qm", "lib"], in: library)
        try sandbox.git(["-c", "protocol.file.allow=always", "submodule", "add", "-q", library.path, "sub"])
        try sandbox.git(["commit", "-qm", "sub"])

        let client = sandbox.client
        let repository = Repository(root: sandbox.root, git: client)
        await repository.refresh()
        #expect(repository.status?.entries.isEmpty == true)
        let watcher = WorkspaceWatcher(
            root: sandbox.root, watching: FSEventsWatcher(), ignore: client, layout: client, repository: repository)
        try await watcher.start()
        try await Task.sleep(for: .milliseconds(200))

        try sandbox.git(["commit", "-q", "--allow-empty", "-m", "inside"], in: sandbox.url.appendingPathComponent("sub"))

        #expect(await waitFor { repository.status?.entries.contains { $0.path == "sub" } == true } != nil)
        watcher.stop()
    }
}

/// Редактор на настоящем FSEvents: вкладки, монитор открытых файлов и запись на диск.
@MainActor
@Suite(.serialized) struct EditorFileWatchingIntegrationTests {
    @MainActor private struct Harness {
        let sandbox: Sandbox
        let editor: EditorSession
        let openFiles: OpenFilesMonitor
        let watcher: WorkspaceWatcher
        let sync: Task<Void, Never>

        func stop() {
            sync.cancel()
            watcher.stop()
            sandbox.remove()
        }
    }

    private func start(_ files: [String: String]) async throws -> Harness {
        let sandbox = try Sandbox()
        for (path, text) in files { try sandbox.write(path, text) }
        let openFiles = OpenFilesMonitor(root: sandbox.root, reader: DiskFileReader())
        let editor = EditorSession(files: DiskTextFileStore(root: sandbox.root), baseline: nil)
        editor.connect(to: openFiles)
        let sync = Task { await editor.followDiskChanges(of: openFiles) }
        let watcher = WorkspaceWatcher(
            root: sandbox.root, watching: FSEventsWatcher(), ignore: sandbox.client, layout: sandbox.client,
            openFiles: openFiles)
        try await watcher.start()
        try await Task.sleep(for: .milliseconds(200))
        return Harness(sandbox: sandbox, editor: editor, openFiles: openFiles, watcher: watcher, sync: sync)
    }

    @Test func externalEditReloadsCleanFileAndOwnSaveDoesNot() async throws {
        let harness = try await start(["doc.txt": "v1"])
        defer { harness.stop() }
        let editor = harness.editor
        await editor.open("doc.txt")
        let document = try #require(editor.selected)

        try harness.sandbox.write("doc.txt", "v2")
        #expect(await waitFor { document.loadedText == "v2" } != nil, "внешняя правка перечитана")
        let reloads = document.contentVersion

        // Своя запись (⌘S) — ни перезагрузки, ни конфликта.
        document.textSource = { "mine" }
        editor.markEdited("doc.txt")
        #expect(await editor.save("doc.txt"))
        try await Task.sleep(for: .milliseconds(700))
        #expect(document.contentVersion == reloads)
        #expect(harness.openFiles.conflicts.isEmpty)
        #expect(!document.hasUnsavedChanges)
    }

    @Test func externalEditWithUnsavedChangesShowsConflictAndBothResolutionsWork() async throws {
        let harness = try await start(["doc.txt": "v1"])
        defer { harness.stop() }
        let editor = harness.editor
        let openFiles = harness.openFiles
        await editor.open("doc.txt")
        let document = try #require(editor.selected)
        final class Buffer { var text = "mine" }
        let buffer = Buffer()
        document.textSource = { buffer.text }
        editor.markEdited("doc.txt")

        // Оставить моё: правки остаются, ⌘S перезаписывает диск.
        try harness.sandbox.write("doc.txt", "theirs-1")
        #expect(await waitFor { openFiles.conflicts == [OpenFileConflict(path: "doc.txt", kind: .modified)] } != nil)
        editor.resolveConflict(openFiles.conflicts[0], .keepMine, in: openFiles)
        #expect(openFiles.conflicts.isEmpty)
        #expect(document.hasUnsavedChanges)
        #expect(await editor.save("doc.txt"))
        let onDisk = try String(contentsOf: harness.sandbox.url.appendingPathComponent("doc.txt"), encoding: .utf8)
        #expect(onDisk == "mine")

        // Перезагрузить: правки отброшены, буфер — версия с диска.
        buffer.text = "mine-2"
        editor.markEdited("doc.txt")
        try harness.sandbox.write("doc.txt", "theirs-2")
        #expect(await waitFor { openFiles.conflicts.count == 1 } != nil)
        editor.resolveConflict(openFiles.conflicts[0], .reload, in: openFiles)
        document.textSource = nil
        #expect(await waitFor { document.loadedText == "theirs-2" && !document.hasUnsavedChanges } != nil)
    }

    @Test func deletionClosesCleanTabAndConflictsForEditedOne() async throws {
        let harness = try await start(["a.txt": "a", "b.txt": "b"])
        defer { harness.stop() }
        let editor = harness.editor
        let openFiles = harness.openFiles
        await editor.open("a.txt")
        await editor.open("b.txt")
        editor.document(for: "b.txt")?.textSource = { "mine" }
        editor.markEdited("b.txt")

        try FileManager.default.removeItem(at: harness.sandbox.url.appendingPathComponent("a.txt"))
        #expect(await waitFor { editor.document(for: "a.txt") == nil } != nil, "чистая вкладка закрыта")

        try FileManager.default.removeItem(at: harness.sandbox.url.appendingPathComponent("b.txt"))
        #expect(await waitFor { openFiles.conflicts == [OpenFileConflict(path: "b.txt", kind: .deleted)] } != nil)
        editor.resolveConflict(openFiles.conflicts[0], .keepMine, in: openFiles)
        #expect(editor.document(for: "b.txt")?.isDeletedOnDisk == true)
        #expect(await editor.save("b.txt"), "⌘S создаёт файл заново")
        #expect(FileManager.default.fileExists(atPath: harness.sandbox.url.appendingPathComponent("b.txt").path))
    }
}
