import Core
import Foundation
import Testing
@testable import Git

/// Интеграционные тесты адаптера на временных репозиториях с настоящим git.
@Suite struct GitIntegrationTests {
    @Test func locatesRepositoryRootFromSubdirectoryAndFile() async throws {
        let repo = try TestRepository()
        try repo.write("src/deep/file.txt", "x\n")
        let fromDirectory = try await repo.cli.repositoryRoot(
            containing: repo.url.appendingPathComponent("src/deep").path)
        let fromFile = try await repo.cli.repositoryRoot(
            containing: repo.url.appendingPathComponent("src/deep/file.txt").path)
        #expect(fromDirectory == repo.root)
        #expect(fromFile == repo.root)
    }

    @Test func nonRepositoryIsClassified() async throws {
        let folder = try TestRepository(initialize: false)
        await #expect {
            _ = try await folder.cli.repositoryRoot(containing: folder.url.path)
        } throws: { ($0 as? GitError)?.kind == .notARepository }
    }

    @Test func missingExecutableIsClassified() async throws {
        let repo = try TestRepository()
        let client = GitRepositoryClient(
            root: repo.root, executableURL: URL(fileURLWithPath: "/nonexistent/git"), environment: repo.environment)
        await #expect {
            _ = try await client.status()
        } throws: { ($0 as? GitError)?.kind == .executableNotFound }
    }

    @Test func statusReportsStagedUnstagedUntrackedAndRenamed() async throws {
        let repo = try TestRepository()
        let empty = try await repo.client.status()
        #expect(empty.branch.head == nil && empty.branch.name == "main" && empty.entries.isEmpty)

        try repo.write("a.txt", "a\n")
        try repo.write("b.txt", "b\n")
        try repo.write("old name.txt", "rename me\n")
        try repo.commitAll("initial")
        try repo.write("a.txt", "a changed\n")
        try repo.write("b.txt", "b staged\n")
        try repo.git(["add", "b.txt"])
        try repo.git(["mv", "old name.txt", "new name.txt"])
        try repo.write("dir/untracked é.txt", "u\n")

        let status = try await repo.client.status()
        #expect(status.branch.head == ObjectID(try repo.head()))
        let byPath = Dictionary(uniqueKeysWithValues: status.entries.map { ($0.path, $0) })
        #expect(byPath["a.txt"] == StatusEntry(path: "a.txt", workTree: .modified))
        #expect(byPath["b.txt"] == StatusEntry(path: "b.txt", index: .modified))
        #expect(byPath["new name.txt"] == StatusEntry(path: "new name.txt", originalPath: "old name.txt", index: .renamed))
        #expect(byPath["dir/untracked é.txt"]?.kind == .untracked)
        #expect(try await repo.client.inProgressOperation() == .none)
    }

    @Test func diffTargetsAndFileContents() async throws {
        let repo = try TestRepository()
        try repo.write("f.txt", "1\n2\n3\n")
        try repo.commitAll("initial")
        try repo.write("f.txt", "1\nstaged\n3\n")
        try repo.git(["add", "f.txt"])
        try repo.write("f.txt", "1\nstaged\n3\nworktree\n")
        try repo.write("new.txt", "brand new")

        let unstaged = try await repo.client.diff(.workingTree, paths: [], contextLines: 3)
        #expect(unstaged.count == 1)
        #expect(unstaged[0].hunks[0].lines.filter { $0.kind == .added }.map(\.text) == ["worktree"])

        let staged = try await repo.client.diff(.staged, paths: ["f.txt"], contextLines: 3)
        #expect(staged[0].hunks[0].lines.filter { $0.kind != .context }.map(\.text) == ["2", "staged"])

        let all = try await repo.client.diff(.workingTreeAgainstHead, paths: [], contextLines: 0)
        #expect(all[0].hunks.count == 2)

        let untracked = try await repo.client.diff(.untracked("new.txt"), paths: [], contextLines: 3)
        #expect(untracked.count == 1)
        #expect(untracked[0].change == .added && untracked[0].newPath == "new.txt")
        #expect(untracked[0].hunks[0].lines[0].missingNewline)

        let commitDiff = try await repo.client.diff(.commit(ObjectID(try repo.head())), paths: [], contextLines: 3)
        #expect(commitDiff.map(\.path) == ["f.txt"] && commitDiff[0].change == .added)

        #expect(try await repo.client.content(of: "f.txt", at: .head).utf8String == "1\n2\n3\n")
        #expect(try await repo.client.content(of: "f.txt", at: .index).utf8String == "1\nstaged\n3\n")
        #expect(try await repo.client.content(of: "f.txt", at: .workingTree).utf8String == "1\nstaged\n3\nworktree\n")
        await #expect(throws: GitError.self) { _ = try await repo.client.content(of: "missing", at: .head) }
    }

    @Test func partialStageAndUnstageThroughPatchBuilder() async throws {
        let repo = try TestRepository()
        let original = (1...20).map { "line \($0)" }
        try repo.write("f.txt", original.joined(separator: "\n") + "\n")
        try repo.commitAll("initial")
        var changed = original
        changed[1] = "line 2 changed"
        changed.insert("inserted after 10", at: 10)
        changed[19] = "line 19 changed"
        try repo.write("f.txt", changed.joined(separator: "\n") + "\n")

        let diff = try #require(try await repo.client.diff(.workingTree, paths: ["f.txt"], contextLines: 1).first)
        #expect(diff.hunks.count == 3)
        // Индексируем второй и третий чанки, но в третьем — только добавленную строку.
        var selection = PatchBuilder.changeLines(ofHunk: 1, in: diff)
        let third = diff.hunks[2]
        let addedInThird = try #require(third.lines.firstIndex { $0.kind == .added })
        selection.insert(DiffLineID(hunk: 2, line: addedInThird))
        let patch = try #require(try PatchBuilder.patch(for: diff, selecting: selection, direction: .stage))
        try await repo.client.applyToIndex(patch)

        var expectedIndex = original
        expectedIndex.insert("inserted after 10", at: 10)
        expectedIndex.insert("line 19 changed", at: 20)
        #expect(try await repo.client.content(of: "f.txt", at: .index).utf8String
            == expectedIndex.joined(separator: "\n") + "\n")
        // Рабочее дерево не тронуто.
        #expect(try repo.read("f.txt") == changed.joined(separator: "\n") + "\n")

        // Снимаем с индекса только вставку после 10-й строки.
        let staged = try #require(try await repo.client.diff(.staged, paths: ["f.txt"], contextLines: 1).first)
        let insertion = try #require(staged.hunks.firstIndex { $0.lines.contains { $0.text == "inserted after 10" } })
        let unstagePatch = try #require(
            try PatchBuilder.patch(
                for: staged, selecting: PatchBuilder.changeLines(ofHunk: insertion, in: staged), direction: .unstage))
        try await repo.client.applyToIndex(unstagePatch)
        var afterUnstage = original
        afterUnstage.insert("line 19 changed", at: 19)
        #expect(try await repo.client.content(of: "f.txt", at: .index).utf8String
            == afterUnstage.joined(separator: "\n") + "\n")
    }

    @Test func partialStageWithZeroContextDiff() async throws {
        let repo = try TestRepository()
        let original = (1...10).map { "line \($0)" }
        try repo.write("f.txt", original.joined(separator: "\n") + "\n")
        try repo.commitAll("initial")
        var changed = original
        changed[2] = "three"
        changed[6] = "seven"
        try repo.write("f.txt", changed.joined(separator: "\n") + "\n")

        let diff = try #require(try await repo.client.diff(.workingTree, paths: ["f.txt"], contextLines: 0).first)
        #expect(diff.hunks.count == 2)
        let patch = try #require(
            try PatchBuilder.patch(for: diff, selecting: PatchBuilder.changeLines(ofHunk: 1, in: diff), direction: .stage))
        try await repo.client.applyToIndex(patch)
        var expected = original
        expected[6] = "seven"
        #expect(try await repo.client.content(of: "f.txt", at: .index).utf8String == expected.joined(separator: "\n") + "\n")
    }

    @Test func revisionsAreNotParsedAsOptions() async throws {
        let repo = try TestRepository()
        try repo.write("a.txt", "a\n")
        try repo.commitAll("initial")
        let target = repo.url.appendingPathComponent("injected.txt")
        await #expect(throws: GitError.self) {
            _ = try await repo.client.log(LogQuery(revisions: .revisions(["--output=\(target.path)"])))
        }
        #expect(!FileManager.default.fileExists(atPath: target.path))
        await #expect(throws: GitError.self) { try await repo.client.push(PushOptions(refspec: "main")) }
        await #expect(throws: GitError.self) { try await repo.client.pull(PullOptions(branch: "main")) }
    }

    @Test func stageUnstageDiscardAndCommit() async throws {
        let repo = try TestRepository()
        try repo.write("first.txt", "1\n")
        // До первого коммита: stage и unstage работают без HEAD.
        try await repo.client.stage(["first.txt"])
        #expect(try await repo.client.status().staged.map(\.path) == ["first.txt"])
        try await repo.client.unstage(["first.txt"])
        #expect(try await repo.client.status().entries.map(\.kind) == [.untracked])

        try await repo.client.stage(["first.txt"])
        let first = try await repo.client.commit(message: "First\n\nBody", options: CommitOptions())
        #expect(first == ObjectID(try repo.head()))
        #expect(try repo.git(["log", "-1", "--format=%B"]).trimmingCharacters(in: .newlines) == "First\n\nBody")

        try repo.write("first.txt", "changed\n")
        try await repo.client.discardWorkingTreeChanges(["first.txt"])
        #expect(try repo.read("first.txt") == "1\n")

        await #expect {
            _ = try await repo.client.commit(message: "empty", options: CommitOptions())
        } throws: { ($0 as? GitError)?.kind == .nothingToCommit }

        let amended = try await repo.client.commit(message: "Amended", options: CommitOptions(amend: true))
        #expect(amended != first)
        #expect(try await repo.client.log(LogQuery()).map(\.subject) == ["Amended"])
    }

    @Test func commitRunsHooksUnlessSkipped() async throws {
        let repo = try TestRepository()
        let hook = repo.url.appendingPathComponent(".git/hooks/pre-commit")
        try "#!/bin/sh\necho 'hook says no' >&2\nexit 1\n".write(to: hook, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hook.path)
        try repo.write("a.txt", "a\n")
        try await repo.client.stage(["a.txt"])
        await #expect {
            _ = try await repo.client.commit(message: "blocked", options: CommitOptions())
        } throws: { ($0 as? GitError)?.message.contains("hook says no") == true }
        _ = try await repo.client.commit(message: "skipped", options: CommitOptions(skipHooks: true))
        #expect(try await repo.client.log(LogQuery()).count == 1)
    }

    @Test func logReturnsParentsInTopoOrderAndEmptyRepoIsEmpty() async throws {
        let repo = try TestRepository()
        #expect(try await repo.client.log(LogQuery()).isEmpty)
        try repo.write("a.txt", "a\n")
        try repo.commitAll("root")
        try repo.git(["switch", "-q", "-c", "feature"])
        try repo.write("b.txt", "b\n")
        try repo.commitAll("feature work")
        try repo.git(["switch", "-q", "main"])
        try repo.write("c.txt", "c\n")
        try repo.commitAll("main work")
        try repo.git(["merge", "-q", "--no-ff", "--no-edit", "feature"])

        let commits = try await repo.client.log(LogQuery())
        #expect(commits.count == 4)
        #expect(commits[0].isMerge && commits[0].parents.count == 2)
        #expect(commits.last?.subject == "root" && commits.last?.parents.isEmpty == true)
        #expect(commits[0].author.name == "Test User")
        let page = try await repo.client.log(LogQuery(maxCount: 2, skip: 1))
        #expect(page.map(\.id) == Array(commits[1...2]).map(\.id))
        let byPath = try await repo.client.log(LogQuery(paths: ["b.txt"]))
        #expect(byPath.map(\.subject) == ["feature work"])
    }

    @Test func branchesRefsRemotesFetchPushPull() async throws {
        let remote = try TestRepository(bare: true)
        let repo = try TestRepository()
        try repo.write("a.txt", "a\n")
        try repo.commitAll("initial")
        try repo.git(["remote", "add", "origin", remote.url.path])
        try repo.git(["tag", "-a", "v1", "-m", "release"])

        try await repo.client.push(PushOptions(remote: "origin", refspec: "main", setUpstream: true))
        try await repo.client.createBranch("feature", startPoint: nil)
        try await repo.client.checkout(.branch("feature"))
        #expect(try await repo.client.status().branch.name == "feature")
        try await repo.client.checkout(.newBranch("topic", startPoint: "main"))
        try await repo.client.checkout(.detached("main"))
        #expect(try await repo.client.status().branch.isDetached)
        try await repo.client.checkout(.branch("main"))
        try await repo.client.deleteBranch("topic", force: false)

        let refs = try await repo.client.refs()
        let names = refs.map(\.fullName)
        #expect(names.contains("refs/heads/feature") && !names.contains("refs/heads/topic"))
        #expect(names.contains("refs/remotes/origin/main"))
        let main = try #require(refs.first { $0.fullName == "refs/heads/main" })
        #expect(main.isHead && main.upstream == "refs/remotes/origin/main" && main.ahead == 0)
        let tag = try #require(refs.first { $0.fullName == "refs/tags/v1" })
        #expect(tag.commit == ObjectID(try repo.head()) && tag.target != tag.commit)
        #expect(try await repo.client.remotes() == [
            Remote(name: "origin", fetchURL: remote.url.path, pushURL: remote.url.path),
        ])

        // Второй клон пушит коммит; первый делает fetch и pull.
        let other = repo.url.deletingLastPathComponent().appendingPathComponent("other")
        try repo.git(["clone", "-q", remote.url.path, other.path], in: repo.url.deletingLastPathComponent())
        try "from other\n".write(to: other.appendingPathComponent("b.txt"), atomically: true, encoding: .utf8)
        try repo.git(["add", "b.txt"], in: other)
        try repo.git(["commit", "-q", "-m", "other"], in: other)
        try repo.git(["push", "-q"], in: other)

        try await repo.client.fetch(FetchOptions(remote: "origin"))
        #expect(try await repo.client.status().branch.behind == 1)
        try await repo.client.pull(PullOptions(mode: .fastForwardOnly))
        #expect(try repo.read("b.txt") == "from other\n")

        // Расхождение: push отклоняется.
        try repo.write("c.txt", "c\n")
        try repo.commitAll("local")
        try "again\n".write(to: other.appendingPathComponent("b.txt"), atomically: true, encoding: .utf8)
        try repo.git(["commit", "-q", "-am", "other again"], in: other)
        try repo.git(["push", "-q"], in: other)
        await #expect {
            try await repo.client.push(PushOptions())
        } throws: { ($0 as? GitError)?.kind == .pushRejected }
    }

    @Test func mergeConflictIsReportedAndCanBeAborted() async throws {
        let repo = try TestRepository()
        try repo.write("a.txt", "base\n")
        try repo.commitAll("base")
        try repo.git(["switch", "-q", "-c", "feature"])
        try repo.write("a.txt", "feature\n")
        try repo.commitAll("feature")
        try repo.git(["switch", "-q", "main"])
        try repo.write("a.txt", "main\n")
        try repo.commitAll("main")

        await #expect {
            try await repo.client.merge("feature", options: MergeOptions())
        } throws: { ($0 as? GitError)?.kind == .conflicts }
        #expect(try await repo.client.inProgressOperation() == .merge)
        #expect(try await repo.client.status().conflicted.map(\.path) == ["a.txt"])
        // Конфликтный файл не ломает разбор диффа рабочего дерева.
        _ = try await repo.client.diff(.workingTree, paths: [], contextLines: 3)
        try await repo.client.control(.merge, .abort)
        #expect(try await repo.client.inProgressOperation() == .none)
        #expect(try repo.read("a.txt") == "main\n")

        await #expect {
            try await repo.client.rebase(onto: "feature")
        } throws: { ($0 as? GitError)?.kind == .conflicts }
        #expect(try await repo.client.inProgressOperation() == .rebase)
        try await repo.client.control(.rebase, .abort)
        #expect(try await repo.client.inProgressOperation() == .none)
    }

    @Test func checkoutOverLocalChangesIsClassified() async throws {
        let repo = try TestRepository()
        try repo.write("a.txt", "base\n")
        try repo.commitAll("base")
        try repo.git(["switch", "-q", "-c", "other"])
        try repo.write("a.txt", "other\n")
        try repo.commitAll("other")
        try repo.git(["switch", "-q", "main"])
        try repo.write("a.txt", "dirty\n")
        await #expect {
            try await repo.client.checkout(.branch("other"))
        } throws: { ($0 as? GitError)?.kind == .localChangesWouldBeOverwritten }
    }
}

@Suite struct ProcessRunnerTests {
    /// Порог времени — защита от зависания, а не замер скорости: дочерний процесс спит
    /// `childSeconds`, ответ после отмены должен прийти задолго до его выхода даже на
    /// перегруженном раннере CI.
    private static let childSeconds = 120
    private static let returnLimit = Duration.seconds(60)

    @Test func cancellationTerminatesLongProcess() async throws {
        let started = ContinuousClock.now
        let task = Task {
            try await ProcessRunner().run(
                executable: URL(fileURLWithPath: "/bin/sleep"), arguments: ["\(Self.childSeconds)"], currentDirectory: nil,
                environment: [:])
        }
        try await Task.sleep(for: .milliseconds(200))
        task.cancel()
        await #expect(throws: CancellationError.self) { _ = try await task.value }
        #expect(ContinuousClock.now - started < Self.returnLimit)
    }

    @Test func cancellationReturnsEvenIfChildKeepsPipeOpen() async throws {
        let started = ContinuousClock.now
        let task = Task {
            // Внук держит stdout открытым после выхода оболочки.
            try await ProcessRunner().run(
                executable: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", "sleep \(Self.childSeconds) & wait"],
                currentDirectory: nil, environment: [:])
        }
        try await Task.sleep(for: .milliseconds(200))
        task.cancel()
        await #expect(throws: CancellationError.self) { _ = try await task.value }
        #expect(ContinuousClock.now - started < Self.returnLimit)
    }

    @Test func returnsSoonAfterExitEvenIfBackgroundChildHoldsPipe() async throws {
        // Как post-commit хук, запустивший фоновую задачу: оболочка выходит сразу.
        let started = ContinuousClock.now
        let output = try await ProcessRunner().run(
            executable: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", "echo done; sleep \(Self.childSeconds) & exit 0"],
            currentDirectory: nil, environment: [:])
        #expect(output.exitCode == 0)
        #expect(output.stdout.utf8String == "done\n")
        #expect(ContinuousClock.now - started < Self.returnLimit)
    }

    @Test func stdinToExitedProcessDoesNotRaiseSigpipe() async throws {
        // Процесс не читает stdin и выходит: запись в закрытый пайп не должна убить тестовый процесс.
        for _ in 0..<5 {
            let output = try await ProcessRunner().run(
                executable: URL(fileURLWithPath: "/usr/bin/true"), arguments: [], currentDirectory: nil,
                environment: [:], stdin: Array(repeating: 0x61, count: 4_000_000))
            #expect(output.exitCode == 0)
        }
    }

    @Test func passesStdinAndCollectsLargeOutput() async throws {
        let input = Array(repeating: UInt8(ascii: "x"), count: 1_000_000)
        let output = try await ProcessRunner().run(
            executable: URL(fileURLWithPath: "/bin/cat"), arguments: [], currentDirectory: nil, environment: [:],
            stdin: input)
        #expect(output.exitCode == 0)
        #expect(output.stdout == input)
    }

    @Test func loginShellEnvironmentParsingSkipsRcNoise() {
        let marker = "__MEATPROXYIDE_ENV__"
        let raw = Array("noise from zshrc\n\0\(marker)\0PATH=/a:/b\0MULTI=line1\nline2\0".utf8)
        #expect(ShellEnvironmentOutput.parse(raw) == ["PATH": "/a:/b", "MULTI": "line1\nline2"])
    }

    @Test func resolvedEnvironmentIsNonInteractive() async {
        let environment = GitEnvironment(overrides: ["EXTRA": "1"]) { ["LC_ALL": "ru_RU.UTF-8", "PATH": "/bin"] }
        let resolved = await environment.resolved()
        #expect(resolved["GIT_TERMINAL_PROMPT"] == "0")
        #expect(resolved["GIT_EDITOR"] == "true")
        #expect(resolved["LC_ALL"] == nil && resolved["LC_MESSAGES"] == "C" && resolved["LC_CTYPE"] == "ru_RU.UTF-8")
        #expect(resolved["EXTRA"] == "1" && resolved["PATH"] == "/bin")
    }
}
