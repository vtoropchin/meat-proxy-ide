import Core
import Foundation
import Testing
@testable import Git

/// Разрешение конфликтов на настоящем git: rebase и merge во временных репозиториях.
@Suite struct ConflictsIntegrationTests {
    /// main и feature от общей базы; обе меняют a.txt, feature удаляет d.txt, main его меняет.
    /// feature: два коммита — конфликтный и чистый (b.txt).
    private func divergedRepository() throws -> TestRepository {
        let repo = try TestRepository()
        try repo.write("a.txt", "base\n")
        try repo.write("d.txt", "keep\n")
        try repo.commitAll("base")
        try repo.git(["switch", "-q", "-c", "feature"])
        try repo.write("a.txt", "feature\n")
        try repo.git(["rm", "-q", "d.txt"])
        try repo.commitAll("feature change")
        try repo.write("b.txt", "second\n")
        try repo.commitAll("feature second")
        try repo.git(["switch", "-q", "main"])
        try repo.write("a.txt", "main\n")
        try repo.write("d.txt", "main edit\n")
        try repo.commitAll("main change")
        try repo.git(["switch", "-q", "feature"])
        return repo
    }

    private func startRebase(_ repo: TestRepository) async throws {
        await #expect {
            try await repo.client.rebase(onto: "main")
        } throws: { ($0 as? GitError)?.kind == .conflicts }
    }

    @Test func rebaseDetailsNameBranchTargetAndStoppedCommit() async throws {
        let repo = try divergedRepository()
        try await startRebase(repo)

        let details = try await repo.client.inProgressOperationDetails()
        #expect(details.operation == .rebase)
        #expect(details.rebasingBranch == "feature")
        #expect(details.target?.subject == "main change")
        #expect(details.target?.id.hex == (try repo.git(["rev-parse", "main"]).trimmingCharacters(in: .whitespacesAndNewlines)))
        #expect(details.applying?.subject == "feature change")

        let conflicts = try await repo.client.status().conflicted
        #expect(conflicts.map(\.path) == ["a.txt", "d.txt"])
        #expect(conflicts.map(\.kind) == [.conflicted(.bothModified), .conflicted(.deletedByThem)])
    }

    @Test func acceptYoursDuringRebaseKeepsTheReplayedCommitAndRebaseCompletes() async throws {
        let repo = try divergedRepository()
        try await startRebase(repo)
        let repository = await Repository(root: repo.root, git: repo.client)
        let model = await ConflictsModel(repository: repository)
        await repository.refresh()

        await model.accept(.yours, paths: ["a.txt", "d.txt"])
        #expect(await model.failure == nil)
        // Yours при rebase — переносимый коммит feature: a.txt его, d.txt он удалил.
        #expect(try repo.read("a.txt") == "feature\n")
        #expect(!FileManager.default.fileExists(atPath: repo.url.appendingPathComponent("d.txt").path))
        #expect(await model.files.isEmpty)
        #expect(await model.canContinue)

        await model.control(.continue)
        #expect(await model.failure == nil)
        #expect(await repository.operation == .none)
        #expect(await model.notice == "Rebase completed")
        let log = try repo.git(["log", "--format=%s"]).split(separator: "\n")
        #expect(log == ["feature second", "feature change", "main change", "base"])
        #expect(try repo.read("b.txt") == "second\n")
    }

    @Test func acceptTheirsDuringRebaseTakesTheUpstreamVersion() async throws {
        let repo = try divergedRepository()
        try await startRebase(repo)

        try await repo.client.resolveConflict("a.txt", ConflictRules.resolution(for: .bothModified, accepting: .theirs, during: .rebase))
        try await repo.client.resolveConflict("d.txt", ConflictRules.resolution(for: .deletedByThem, accepting: .theirs, during: .rebase))
        #expect(try repo.read("a.txt") == "main\n")
        #expect(try repo.read("d.txt") == "main edit\n")
        #expect(try await repo.client.status().conflicted.isEmpty)
    }

    @Test func abortFromModelRestoresTheBranch() async throws {
        let repo = try divergedRepository()
        let before = try repo.head()
        try await startRebase(repo)
        let repository = await Repository(root: repo.root, git: repo.client)
        let model = await ConflictsModel(repository: repository)
        await repository.refresh()
        #expect(await model.canAbort)
        #expect(await !model.canContinue)

        await model.control(.abort)
        #expect(await model.failure == nil)
        #expect(await repository.operation == .none)
        #expect(await model.notice == "Rebase aborted")
        #expect(try repo.head() == before)
        #expect(try repo.read("a.txt") == "feature\n")
    }

    @Test func continueThatStopsOnTheNextConflictIsNotAFailure() async throws {
        let repo = try TestRepository()
        try repo.write("a.txt", "base\n")
        try repo.commitAll("base")
        try repo.git(["switch", "-q", "-c", "feature"])
        try repo.write("a.txt", "one\n")
        try repo.commitAll("one")
        try repo.write("a.txt", "two\n")
        try repo.commitAll("two")
        try repo.git(["switch", "-q", "main"])
        try repo.write("a.txt", "main\n")
        try repo.commitAll("main")
        try repo.git(["switch", "-q", "feature"])
        try await startRebase(repo)
        let repository = await Repository(root: repo.root, git: repo.client)
        let model = await ConflictsModel(repository: repository)
        await repository.refresh()

        await model.accept(.theirs)  // ничего не выбрано — ничего не делает
        #expect(await model.files.count == 1)
        await MainActor.run { model.selection = ["a.txt"] }
        // Theirs (main): коммит «one» становится пустым, а «two» (one → two) не ложится на main.
        await model.accept(.theirs)
        await model.control(.continue)
        #expect(await model.failure == nil)
        #expect(await model.notice == "Stopped on conflicts in the next commit")
        #expect(await repository.operation == .rebase)
        #expect(await model.files.map(\.path) == ["a.txt"])
        // Выбор сохранился: тот же файл снова в конфликте, уже на следующем коммите.
        await model.refreshDetails()
        #expect(await model.details?.applying?.subject == "two")

        await model.markResolved(paths: ["a.txt"])
        await model.control(.continue)
        #expect(await repository.operation == .none)
    }

    @Test func mergeAcceptTheirsMarkResolvedAndContinue() async throws {
        let repo = try divergedRepository()
        try repo.git(["switch", "-q", "main"])
        await #expect {
            try await repo.client.merge("feature", options: MergeOptions())
        } throws: { ($0 as? GitError)?.kind == .conflicts }

        let details = try await repo.client.inProgressOperationDetails()
        #expect(details.operation == .merge)
        #expect(details.target?.subject == "feature second")
        #expect(details.applying == nil)

        // При merge стороны не переворачиваются: theirs — feature, удалившая d.txt.
        #expect(ConflictRules.resolution(for: .deletedByThem, accepting: .theirs, during: .merge) == .delete)
        try await repo.client.resolveConflict("d.txt", .delete)
        try repo.write("a.txt", "merged by hand\n")
        try await repo.client.resolveConflict("a.txt", .markResolved)
        #expect(try await repo.client.status().conflicted.isEmpty)

        try await repo.client.control(.merge, .continue)
        #expect(try await repo.client.inProgressOperation() == .none)
        #expect(try repo.read("a.txt") == "merged by hand\n")
        #expect(try repo.git(["rev-list", "--parents", "-n", "1", "HEAD"]).split(separator: " ").count == 3)
    }

    @Test func markResolvedRecordsAFileRemovedByHandAsDeleted() async throws {
        let repo = try divergedRepository()
        try await startRebase(repo)
        try FileManager.default.removeItem(at: repo.url.appendingPathComponent("d.txt"))
        try await repo.client.resolveConflict("d.txt", .markResolved)
        let status = try await repo.client.status()
        #expect(status.conflicted.map(\.path) == ["a.txt"])
        #expect(status.entries.first { $0.path == "d.txt" }?.index == .deleted)
    }

    @Test func detailsWithoutOperationAreEmpty() async throws {
        let repo = try TestRepository()
        try repo.write("a.txt", "base\n")
        try repo.commitAll("base")
        #expect(try await repo.client.inProgressOperationDetails() == InProgressOperationDetails(operation: .none))
    }

    @Test func cherryPickDetailsNameThePickedCommit() async throws {
        let repo = try divergedRepository()
        let picked = try repo.git(["rev-parse", "feature~1"]).trimmingCharacters(in: .whitespacesAndNewlines)
        try repo.git(["switch", "-q", "main"])
        await #expect {
            try await repo.client.cherryPick(ObjectID(picked), mainline: nil)
        } throws: { ($0 as? GitError)?.kind == .conflicts }
        let details = try await repo.client.inProgressOperationDetails()
        #expect(details.operation == .cherryPick)
        #expect(details.applying == CommitSummary(id: ObjectID(picked), subject: "feature change"))
    }
}
