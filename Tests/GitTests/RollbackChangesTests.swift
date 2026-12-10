import Core
import Foundation
import Testing
@testable import Git

/// Rollback (⌥⌘Z) на настоящем git: изменённый и staged файлы возвращаются к HEAD только после
/// подтверждения, неотслеживаемый файл не трогается, отказ ничего не меняет.
@MainActor
@Suite(.serialized) struct RollbackChangesTests {
    private struct Scenario {
        let repo: TestRepository
        let repository: Repository
    }

    private func makeScenario() async throws -> Scenario {
        let repo = try TestRepository()
        try repo.write("tracked.txt", "base\n")
        try repo.write("dir/staged.txt", "base\n")
        try repo.commitAll("base")
        try repo.write("tracked.txt", "local edit\n")
        try repo.write("dir/staged.txt", "staged edit\n")
        try repo.git(["add", "dir/staged.txt"])
        try repo.write("untracked.txt", "new\n")
        let repository = Repository(root: repo.root, git: repo.client)
        await repository.refresh()
        return Scenario(repo: repo, repository: repository)
    }

    private func read(_ repo: TestRepository, _ path: String) throws -> String? {
        try? String(contentsOf: repo.url.appendingPathComponent(path), encoding: .utf8)
    }

    @Test func cancelledConfirmationChangesNothing() async throws {
        let scenario = try await makeScenario()
        let before = try scenario.repo.git(["status", "--porcelain"])
        var asked: [RepoPath] = []
        let count = try await RollbackChanges.run(
            ["tracked.txt", "dir/staged.txt", "untracked.txt"], in: scenario.repository
        ) { paths in
            asked = paths
            return false
        }
        #expect(count == 0)
        // Диалог перечисляет только то, что будет возвращено: неотслеживаемого там нет.
        #expect(Set(asked) == ["tracked.txt", "dir/staged.txt"])
        #expect(try scenario.repo.git(["status", "--porcelain"]) == before)
        #expect(try read(scenario.repo, "tracked.txt") == "local edit\n")
    }

    @Test func confirmedRollbackRestoresTrackedAndStagedAndKeepsUntracked() async throws {
        let scenario = try await makeScenario()
        let count = try await RollbackChanges.run(
            ["tracked.txt", "dir/staged.txt", "untracked.txt"], in: scenario.repository
        ) { _ in true }
        #expect(count == 2)
        #expect(try read(scenario.repo, "tracked.txt") == "base\n")
        #expect(try read(scenario.repo, "dir/staged.txt") == "base\n")
        #expect(try read(scenario.repo, "untracked.txt") == "new\n")
        #expect(try scenario.repo.git(["status", "--porcelain"]) == "?? untracked.txt\n")
    }

    @Test func directoryPathRollsBackChangesInside() async throws {
        let scenario = try await makeScenario()
        let count = try await RollbackChanges.run(["dir"], in: scenario.repository) { _ in true }
        #expect(count == 1)
        #expect(try read(scenario.repo, "dir/staged.txt") == "base\n")
        #expect(try read(scenario.repo, "tracked.txt") == "local edit\n")
    }

    @Test func nothingToRollBackDoesNotAsk() async throws {
        let scenario = try await makeScenario()
        var asked = false
        let count = try await RollbackChanges.run(["untracked.txt"], in: scenario.repository) { _ in
            asked = true
            return true
        }
        #expect(count == 0)
        #expect(!asked)
    }
}

@MainActor
@Suite struct RollbackChangesEntriesTests {
    @Test func renameMatchesSelectedDirectoryByEitherPath() {
        let status = WorkingTreeStatus(
            branch: BranchStatus(name: "main"),
            entries: [StatusEntry(path: "new/a.swift", originalPath: "old/a.swift", index: .renamed)])
        #expect(RollbackChanges.entries(for: ["old"], in: status).count == 1)
        #expect(RollbackChanges.entries(for: ["new"], in: status).count == 1)
        #expect(RollbackChanges.entries(for: ["other"], in: status).isEmpty)
        #expect(RollbackChanges.entries(for: ["ne"], in: status).isEmpty)
    }
}
