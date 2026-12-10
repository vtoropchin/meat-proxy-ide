import Core
import Foundation
import Testing
@testable import Git

/// Сценарии diff-вьюера на настоящем git: загрузка документа и передача отмеченных блоков в коммит.
@Suite struct DiffViewerIntegrationTests {
    private static func lines(_ count: Int, change: (Int) -> String?) -> String {
        (1...count).compactMap { change($0) }.joined(separator: "\n") + "\n"
    }

    @Test func selectedBlocksGoIntoCommitAndTheRestStaysInWorkingTree() async throws {
        let repo = try TestRepository()
        let original = Self.lines(30) { "line \($0)" }
        try repo.write("f.txt", original)
        try repo.commitAll("base")
        // Три блока: замена строки 3, удаление строки 15, добавление после 28.
        let edited = Self.lines(30) { number in
            switch number {
            case 3: "line three"
            case 15: nil
            case 28: "line 28\nadded"
            default: "line \(number)"
            }
        }
        try repo.write("f.txt", edited)

        let result = try await DiffLoader.load(.workingTree("f.txt"), using: repo.client)
        guard case .document(let document) = result else {
            Issue.record("expected document, got \(result)")
            return
        }
        #expect(document.blocks.map(\.kind) == [.modified, .deleted, .inserted])
        // Полный контекст: показан весь файл, один чанк, без пропусков.
        #expect(document.diff.hunks.count == 1)
        #expect(!document.sideBySide.contains { $0.kind == .gap })
        #expect(document.sideBySide.first?.left?.number == 1)
        #expect(document.sideBySide.last?.right?.number == 30)

        var selection = DiffSelection()
        selection.toggle(block: 0, in: document)
        selection.toggle(block: 2, in: document)
        let patch = try #require(try selection.indexPatch(for: document))

        // Индекс по файлу совпадает с HEAD, патч применяется вперёд и коммитится.
        try await repo.client.unstage(["f.txt"])
        try await repo.client.applyToIndex(patch)
        _ = try await repo.client.commit(message: "partial", options: CommitOptions())

        let committed = try repo.git(["show", "HEAD:f.txt"])
        let expected = Self.lines(30) { number in
            switch number {
            case 3: "line three"
            case 28: "line 28\nadded"
            default: "line \(number)"
            }
        }
        #expect(committed == expected)
        // Рабочее дерево не тронуто: невыбранное удаление строки 15 осталось незакоммиченным.
        #expect(try repo.read("f.txt") == edited)
        let rest = try await DiffLoader.load(.workingTree("f.txt"), using: repo.client)
        guard case .document(let remaining) = rest else {
            Issue.record("expected remaining document")
            return
        }
        #expect(remaining.blocks.map(\.kind) == [.deleted])
    }

    @Test func untrackedAndCommitSourcesLoad() async throws {
        let repo = try TestRepository()
        try repo.write("a.txt", "one\ntwo\n")
        try repo.commitAll("base")
        try repo.write("a.txt", "one\n2\n")
        try repo.commitAll("change")
        try repo.write("new.txt", "fresh\n")

        let commit = try await DiffLoader.load(.commit(ObjectID(try repo.head()), "a.txt"), using: repo.client)
        guard case .document(let commitDocument) = commit else {
            Issue.record("expected commit document")
            return
        }
        #expect(commitDocument.sideBySide.map { $0.left?.text } == ["one", "two"])
        #expect(commitDocument.sideBySide.map { $0.right?.text } == ["one", "2"])

        let untracked = try await DiffLoader.load(.untracked("new.txt"), using: repo.client)
        guard case .document(let untrackedDocument) = untracked else {
            Issue.record("expected untracked document")
            return
        }
        #expect(untrackedDocument.sideBySide.map { $0.right?.text } == ["fresh"])
        #expect(untrackedDocument.blocks.map(\.kind) == [.inserted])

        let identical = try await DiffLoader.load(.workingTree("a.txt"), using: repo.client)
        #expect(identical == .identical)
    }

    /// Приёмка (AC задачи diff): дифф файла на 5k строк открывается < 300 мс. Здесь — часть
    /// «git + разбор + документ», бюджет 200 мс; «документ + показ + отрисовка» — 100 мс
    /// в UITests (`fiveThousandLineDiffOpensWithinBudget`), в сумме — бюджет AC.
    ///
    /// Меряется процессорное время самой работы, а не wall-clock: процесс git — по `wait4`
    /// (CPU дочернего процесса), разбор и документ — по CPU своего потока. На свободной машине
    /// путь однопоточный и wall ≈ CPU, а параллельные тесты `make test` (Swift Testing и
    /// десятки процессов git) растягивают wall-clock, но не чужое процессорное время.
    /// Берётся медиана из пяти замеров после прогрева. Wall-clock печатается для справки.
    @Test func fiveThousandLineFileLoadsWithinBudget() async throws {
        let repo = try TestRepository()
        let count = 5_000
        try repo.write("big.swift", Self.lines(count) { "    let value\($0) = compute(\($0), factor: 42) // line \($0)" })
        try repo.commitAll("base")
        // Каждая 10-я строка изменена, каждая 50-я удалена, каждая 70-я с добавленной строкой.
        try repo.write("big.swift", Self.lines(count) { number in
            if number % 50 == 0 { return nil }
            var line = "    let value\(number) = compute(\(number), factor: 42) // line \(number)"
            if number % 10 == 0 { line = "    let value\(number) = compute(\(number) + 1, factor: 43) // line \(number)" }
            if number % 70 == 0 { line += "\n    print(value\(number))" }
            return line
        })

        // Та же команда, что строит адаптер для `.workingTreeAgainstHead` (GitRepositoryClient.diff);
        // эквивалентность проверяется ниже сравнением документов.
        let arguments = [
            "diff", "HEAD", "-M", "--no-color", "--no-ext-diff", "--no-textconv", "--no-relative",
            "--submodule=short", "--src-prefix=a/", "--dst-prefix=b/", "-U\(DiffDocument.fullFileContext)",
            "--", "big.swift",
        ]
        // Настоящий бинарник git (/usr/bin/git — трамплин xcrun), чтобы wait4 учёл всю работу.
        let gitCore = try repo.git(["--exec-path"]).trimmingCharacters(in: .whitespacesAndNewlines)
        let git = gitCore + "/git"

        var samples: [(cpu: Duration, wall: Duration)] = []
        var document: DiffDocument?
        for run in 0..<6 {
            let started = ContinuousClock.now
            let spawned = try SpawnedGit.run(git, arguments, in: repo)
            var parsed: DiffDocument?
            let ownCPU = try ThreadCPU.measure {
                parsed = try DiffParser.parse(spawned.stdout).first.map(DiffDocument.init(diff:))
            }
            let wall = ContinuousClock.now - started
            document = parsed
            if run > 0 { samples.append((spawned.cpu + ownCPU, wall)) }  // первый — прогрев
        }
        let loaded = try #require(document)
        let cpu = samples.map(\.cpu).sorted()[samples.count / 2]
        let wall = samples.map(\.wall).sorted()[samples.count / 2]
        print("DIFF-PERF git+parse+document 5k lines: cpu median \(cpu), wall median \(wall)")

        // Замер — того же пути, что у вьюера: адаптер даёт тот же документ.
        let viaAdapter = try await DiffLoader.load(.workingTree("big.swift"), using: repo.client)
        #expect(viaAdapter == .document(loaded))
        #expect(loaded.sideBySide.count >= count)
        #expect(loaded.blocks.count > 400)
        #expect(cpu < .milliseconds(200))
    }
}

/// Процессорное время текущего потока.
enum ThreadCPU {
    static func measure(_ work: () throws -> Void) rethrows -> Duration {
        let start = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        try work()
        let end = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        return .nanoseconds(Int64(end - start))
    }
}

/// Запуск git с учётом процессорного времени именно этого дочернего процесса (`wait4`).
enum SpawnedGit {
    struct Result {
        var stdout: [UInt8]
        var cpu: Duration
    }

    struct Failure: Error, CustomStringConvertible {
        var description: String
    }

    static func run(_ executable: String, _ arguments: [String], in repo: TestRepository) throws -> Result {
        var environment = ProcessInfo.processInfo.environment
        environment["GIT_CONFIG_GLOBAL"] = repo.url.deletingLastPathComponent().appendingPathComponent(".gitconfig-test").path
        environment["GIT_CONFIG_NOSYSTEM"] = "1"
        environment["HOME"] = repo.url.deletingLastPathComponent().path

        var output: [Int32] = [0, 0]
        guard pipe(&output) == 0 else { throw Failure(description: "pipe failed") }
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_adddup2(&actions, output[1], 1)
        posix_spawn_file_actions_addclose(&actions, output[0])
        posix_spawn_file_actions_addclose(&actions, output[1])
        posix_spawn_file_actions_addchdir_np(&actions, repo.url.path)

        let argv = ([executable] + arguments).map { strdup($0) } + [nil]
        let envp = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer {
            argv.forEach { free($0) }
            envp.forEach { free($0) }
        }
        var pid: pid_t = 0
        let spawnStatus = posix_spawn(&pid, executable, &actions, nil, argv, envp)
        close(output[1])
        guard spawnStatus == 0 else {
            close(output[0])
            throw Failure(description: "posix_spawn \(executable): \(spawnStatus)")
        }
        let handle = FileHandle(fileDescriptor: output[0], closeOnDealloc: true)
        let data = handle.readDataToEndOfFile()

        var status: Int32 = 0
        var usage = rusage()
        guard wait4(pid, &status, 0, &usage) == pid else { throw Failure(description: "wait4 failed") }
        guard status == 0 else { throw Failure(description: "git exited with status \(status)") }
        let micros = Int64(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec) * 1_000_000
            + Int64(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec)
        return Result(stdout: [UInt8](data), cpu: .microseconds(micros))
    }
}
