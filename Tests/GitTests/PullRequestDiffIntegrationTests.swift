import Core
import Foundation
import Testing

@testable import Git

/// Дифф PR/MR поверх настоящего git: remote — локальный bare-репозиторий, ветка PR/MR
/// лежит в `refs/pull/1/head` (как у GitHub), локально её коммитов нет.
@Suite struct PullRequestDiffIntegrationTests {
    @Test func fetchesPullRequestRefWithoutCreatingRefsAndDiffsThreeDot() async throws {
        let remote = try TestRepository(bare: true)
        let author = try TestRepository()
        try author.write("a.txt", "a\n")
        try author.commitAll("initial")
        try author.git(["remote", "add", "origin", remote.url.path])
        try author.git(["push", "-q", "origin", "main"])
        let base = try author.head()
        try author.git(["switch", "-q", "-c", "feature"])
        try author.write("a.txt", "a\nfeature\n")
        try author.write("b.txt", "new\n")
        try author.commitAll("feature")
        let head = try author.head()
        try author.git(["push", "-q", "origin", "HEAD:refs/pull/1/head"])
        // Цель ушла вперёд после ответвления: трёхточечный дифф её изменений не показывает.
        try author.git(["switch", "-q", "main"])
        try author.write("c.txt", "main only\n")
        try author.commitAll("main moves on")
        try author.git(["push", "-q", "origin", "main"])

        let repo = try TestRepository(initialize: false)
        try repo.git(["clone", "-q", "--no-local", remote.url.path, repo.url.path], in: repo.url.deletingLastPathComponent())
        try repo.git(["reset", "-q", "--hard", base])
        let client = repo.client
        let range = DiffTarget.range(base: ObjectID(base), head: ObjectID(head))
        await #expect(throws: GitError.self) { _ = try await client.diff(range, paths: [], contextLines: 0) }
        let refsBefore = try repo.git(["for-each-ref", "--format=%(refname)"])

        try await client.fetch(FetchOptions(remote: "origin", prune: false, refspecs: ["refs/pull/1/head", "refs/heads/main"]))

        let refsAfter = try repo.git(["for-each-ref", "--format=%(refname)"])
        #expect(refsAfter == refsBefore)
        let diffs = try await client.diff(range, paths: [], contextLines: 0)
        #expect(diffs.map(\.path) == ["a.txt", "b.txt"])
        #expect(diffs.map(\.change) == [.modified, .added])
        // Цель на remote ушла вперёд — тот же трёхточечный дифф от новой цели.
        let movedBase = try repo.git(["rev-parse", "origin/main"]).trimmingCharacters(in: .whitespacesAndNewlines)
        let fromMoved = try await client.diff(
            .range(base: ObjectID(movedBase), head: ObjectID(head)), paths: ["a.txt"], contextLines: 3)
        #expect(fromMoved.map(\.path) == ["a.txt"])
    }

    @Test func renamedFileDiffNeedsOldPath() async throws {
        let repo = try TestRepository()
        let lines = (1...30).map { "line \($0)" }.joined(separator: "\n") + "\n"
        try repo.write("A.swift", lines)
        try repo.commitAll("add")
        let base = try repo.head()
        try repo.git(["mv", "A.swift", "B.swift"])
        try repo.write("B.swift", lines.replacingOccurrences(of: "line 5\n", with: "line five\n"))
        try repo.commitAll("rename")
        let head = try repo.head()
        let source = DiffSource.range(base: ObjectID(base), head: ObjectID(head), "B.swift", oldPath: "A.swift")
        guard case .document(let document) = try await DiffLoader.load(source, using: repo.client) else {
            Issue.record("expected a document")
            return
        }
        #expect(document.diff.change == .renamed)
        #expect(document.diff.oldPath == "A.swift")
    }

    @Test func rangeRejectsAbbreviatedOrOptionLikeIDs() async throws {
        let repo = try TestRepository()
        await #expect(throws: GitError.self) {
            _ = try await repo.client.diff(
                .range(base: ObjectID("--output=/tmp/x"), head: ObjectID("HEAD")), paths: [], contextLines: 0)
        }
    }

    @Test func refspecsRequireRemote() async throws {
        let repo = try TestRepository()
        await #expect(throws: GitError.self) {
            try await repo.client.fetch(FetchOptions(refspecs: ["refs/pull/1/head"]))
        }
    }
}
