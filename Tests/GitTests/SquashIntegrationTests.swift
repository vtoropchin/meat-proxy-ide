import Core
import Foundation
import Testing
@testable import Git

/// Squash Commits и дифф нескольких коммитов настоящим git на временных репозиториях.
@Suite struct SquashIntegrationTests {
    /// Линейная история base ← one ← two ← three ← four; возвращает id всех коммитов.
    private func makeHistory(_ repo: TestRepository) throws -> [ObjectID] {
        var ids: [ObjectID] = []
        for (name, content) in [("base", "0\n"), ("one", "1\n"), ("two", "2\n"), ("three", "3\n"), ("four", "4\n")] {
            try repo.write("f.txt", content)
            if name == "two" { try repo.write("only-two.txt", "x\n") }
            try repo.commitAll(name)
            ids.append(ObjectID(try repo.head()))
        }
        return ids
    }

    private func request(_ repo: TestRepository, _ ids: [ObjectID], squash range: ClosedRange<Int>, message: String = "squashed") throws -> SquashRequest {
        SquashRequest(
            branchRef: "refs/heads/main", expectedHead: ids.last!, squashed: Array(ids[range]),
            descendants: Array(ids[(range.upperBound + 1)...]), message: message)
    }

    @Test func squashesHeadSegmentWithoutTouchingIndexAndWorktree() async throws {
        let repo = try TestRepository()
        let ids = try makeHistory(repo)
        // Грязное дерево и проиндексированное изменение переживают squash.
        try repo.write("dirty.txt", "dirty\n")
        try repo.write("staged.txt", "staged\n")
        try repo.git(["add", "staged.txt"])
        let statusBefore = try repo.git(["status", "--porcelain"])
        let treeBefore = try repo.git(["rev-parse", "HEAD^{tree}"])

        let result = try await repo.client.squash(try request(repo, ids, squash: 3...4))

        #expect(try repo.head() == result.newHead.hex && result.squashCommit == result.newHead)
        #expect(try repo.git(["rev-parse", "HEAD^{tree}"]) == treeBefore, "итоговое дерево не меняется")
        #expect(try repo.git(["rev-parse", "HEAD^"]).trimmingCharacters(in: .whitespacesAndNewlines) == ids[2].hex)
        #expect(try repo.git(["log", "--format=%s"]) == "squashed\ntwo\none\nbase\n")
        #expect(try repo.git(["status", "--porcelain"]) == statusBefore, "индекс и рабочее дерево не тронуты")
        #expect(try repo.read("dirty.txt") == "dirty\n")
        #expect(try repo.git(["reflog", "-1", "--format=%gs"]).hasPrefix("squash: 2 commits"))
    }

    @Test func squashInTheMiddleRecreatesDescendantsKeepingAuthorAndMessages() async throws {
        let repo = try TestRepository()
        let ids = try makeHistory(repo)
        // Автор второго коммита (самого старого в отрезке) отличается от коммиттера.
        try repo.git(["commit", "-q", "--allow-empty", "--author=Alice <alice@example.org>", "--date=2020-01-02T03:04:05+0100", "-m", "tail\n\nbody line"])
        let list = ids + [ObjectID(try repo.head())]

        let before = try repo.git(["rev-parse", "HEAD^{tree}"])
        let result = try await repo.client.squash(try request(repo, list, squash: 2...3, message: "two+three"))

        #expect(try repo.git(["log", "--format=%s"]) == "tail\nfour\ntwo+three\none\nbase\n")
        #expect(try repo.git(["rev-parse", "HEAD^{tree}"]) == before)
        #expect(try repo.head() == result.newHead.hex && result.squashCommit != result.newHead)
        // Потомок сохранил автора, дату и полное сообщение.
        #expect(try repo.git(["log", "-1", "--format=%an <%ae> %ad|%B", "--date=raw"]) == "Alice <alice@example.org> 1577930645 +0100|tail\n\nbody line\n\n")
        // Объединённый коммит: автор самого старого выбранного, родитель — one.
        let squashLine = try repo.git(["log", "-1", "--format=%an|%P", result.squashCommit.hex])
        #expect(squashLine == "Test User|\(ids[1].hex)\n")
        #expect(try repo.git(["show", "\(result.squashCommit.hex):only-two.txt"]) == "x\n")
    }

    @Test func squashKeepsAuthorOfOldestSelectedCommit() async throws {
        let repo = try TestRepository()
        try repo.write("a.txt", "a\n")
        try repo.commitAll("base")
        try repo.write("a.txt", "b\n")
        try repo.git(["add", "-A"])
        try repo.git(["commit", "-q", "--author=Bob <bob@example.org>", "--date=2019-05-06T07:08:09+0000", "-m", "bobs"])
        let first = ObjectID(try repo.head())
        try repo.write("a.txt", "c\n")
        try repo.commitAll("mine")
        let second = ObjectID(try repo.head())

        let result = try await repo.client.squash(SquashRequest(
            branchRef: "refs/heads/main", expectedHead: second, squashed: [first, second], descendants: [], message: "both"))
        #expect(try repo.git(["log", "-1", "--format=%an <%ae> %ad|%cn", "--date=raw", result.squashCommit.hex]) == "Bob <bob@example.org> 1557126489 +0000|Test User\n")
    }

    @Test func squashesRootCommitSegment() async throws {
        let repo = try TestRepository()
        let ids = try makeHistory(repo)
        let result = try await repo.client.squash(try request(repo, ids, squash: 0...1))
        #expect(try repo.git(["log", "--format=%s"]) == "four\nthree\ntwo\nsquashed\n")
        #expect(try repo.git(["rev-list", "--max-parents=0", "HEAD"]).trimmingCharacters(in: .whitespacesAndNewlines) == result.squashCommit.hex)
    }

    @Test func staleHeadFailsWithoutChangingHistory() async throws {
        let repo = try TestRepository()
        let ids = try makeHistory(repo)
        try repo.write("f.txt", "5\n")
        try repo.commitAll("five")  // ветка уехала после чтения истории
        let head = try repo.head()
        let log = try repo.git(["log", "--format=%H"])

        await #expect(throws: GitError.self) { try await repo.client.squash(try request(repo, ids, squash: 3...4)) }
        #expect(try repo.head() == head)
        #expect(try repo.git(["log", "--format=%H"]) == log)
    }

    @Test func operationInProgressIsRejectedWithoutChangingHistory() async throws {
        for marker in ["MERGE_HEAD", "CHERRY_PICK_HEAD", "REVERT_HEAD", "rebase-merge", "rebase-apply"] {
            let repo = try TestRepository()
            let ids = try makeHistory(repo)
            let path = repo.url.appendingPathComponent(".git/\(marker)")
            if marker.hasPrefix("rebase") {
                try FileManager.default.createDirectory(at: path, withIntermediateDirectories: true)
            } else {
                try ids[0].hex.write(to: path, atomically: true, encoding: .utf8)
            }
            let head = try repo.head()
            await #expect(throws: GitError.self, "\(marker)") { try await repo.client.squash(try request(repo, ids, squash: 2...3)) }
            #expect(try repo.head() == head)
        }
    }

    @Test func mergeCommitAndGapAreRejected() async throws {
        let repo = try TestRepository()
        try repo.write("a.txt", "base\n")
        try repo.commitAll("base")
        let base = ObjectID(try repo.head())
        try repo.git(["switch", "-q", "-c", "feature"])
        try repo.write("f.txt", "f\n")
        try repo.commitAll("feature")
        let feature = ObjectID(try repo.head())
        try repo.git(["switch", "-q", "main"])
        try repo.write("m.txt", "m\n")
        try repo.commitAll("main")
        let mainTip = ObjectID(try repo.head())
        try repo.git(["merge", "-q", "--no-ff", "--no-edit", "feature"])
        let merge = ObjectID(try repo.head())
        let head = try repo.head()

        await #expect(throws: GitError.self) {
            try await repo.client.squash(SquashRequest(
                branchRef: "refs/heads/main", expectedHead: merge, squashed: [mainTip, merge], descendants: [], message: "x"))
        }
        // Пропуск коммита в цепочке: base и merge не смежны.
        await #expect(throws: GitError.self) {
            try await repo.client.squash(SquashRequest(
                branchRef: "refs/heads/main", expectedHead: merge, squashed: [base, merge], descendants: [], message: "x"))
        }
        _ = feature
        #expect(try repo.head() == head)
    }

    @Test func wrongBranchOrEmptyMessageIsRejected() async throws {
        let repo = try TestRepository()
        let ids = try makeHistory(repo)
        await #expect(throws: GitError.self) { try await repo.client.squash(try request(repo, ids, squash: 3...4, message: "  \n")) }
        try repo.git(["switch", "-q", "--detach"])
        await #expect(throws: GitError.self) { try await repo.client.squash(try request(repo, ids, squash: 3...4)) }
        #expect(try repo.head() == ids[4].hex)
    }

    @Test func messageIsPassedThroughStdinNotArguments() async throws {
        let repo = try TestRepository()
        let ids = try makeHistory(repo)
        let message = "-s --amend $(touch pwned)\n\nline `two` \"quoted\""
        let result = try await repo.client.squash(try request(repo, ids, squash: 3...4, message: message))
        #expect(try repo.git(["log", "-1", "--format=%B", result.squashCommit.hex]) == message + "\n\n")
        #expect(!FileManager.default.fileExists(atPath: repo.url.appendingPathComponent("pwned").path))
    }

    @Test func isPublishedFollowsRemoteBranches() async throws {
        let repo = try TestRepository()
        let ids = try makeHistory(repo)
        #expect(try await repo.client.isPublished(ids[1]) == false)
        try repo.git(["update-ref", "refs/remotes/origin/main", ids[2].hex])
        #expect(try await repo.client.isPublished(ids[1]))
        #expect(try await repo.client.isPublished(ids[2]))
        #expect(try await repo.client.isPublished(ids[3]) == false)
    }

    @Test func spanDiffCoversFirstParentOfOldestToNewest() async throws {
        let repo = try TestRepository()
        let ids = try makeHistory(repo)
        // one..three: f.txt 0 → 3, only-two.txt добавлен.
        let diffs = try await repo.client.diff(.commitSpan(oldest: ids[1], newest: ids[3]), paths: [], contextLines: 0)
        #expect(diffs.map(\.path.rawValue).sorted() == ["f.txt", "only-two.txt"])
        let f = try #require(diffs.first { $0.path == "f.txt" })
        let lines = f.hunks.flatMap(\.lines)
        #expect(lines.map(\.text) == ["0", "3"] && lines.map(\.kind) == [.removed, .added])
        // Путь ограничивает дифф.
        let only = try await repo.client.diff(.commitSpan(oldest: ids[1], newest: ids[3]), paths: ["only-two.txt"], contextLines: 0)
        #expect(only.count == 1 && only[0].change == .added)
        // Корневой коммит: сравнение с пустым деревом.
        let rooted = try await repo.client.diff(.commitSpan(oldest: ids[0], newest: ids[1]), paths: [], contextLines: 0)
        #expect(rooted.map(\.change) == [.added])
    }
}
