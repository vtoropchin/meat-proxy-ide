import Core
import Foundation
import Testing
@testable import Git

/// Попап веток поверх настоящего git: remote — локальный bare-репозиторий во временной папке.
@MainActor
@Suite struct BranchesIntegrationTests {
    /// Push как в окне Push Commits: диалог с настройками по умолчанию, сообщение уходит в статус-бар модели веток.
    @discardableResult
    private func push(_ model: BranchesModel, configure: (PushDialogModel) -> Void = { _ in }) async -> PushDialogModel {
        let dialog = PushDialogModel(
            repository: model.repository, projectName: "p", settings: PushSettingsModel(),
            fileListMode: CommitFileListViewModeModel(), onPushed: { model.post(notice: $0) })
        await dialog.load()
        configure(dialog)
        await dialog.waitUntilLoaded()
        await dialog.push()
        return dialog
    }

    /// Репозиторий с коммитом в main, запушенным в bare-remote `origin` с upstream,
    /// и второй клон того же remote для «чужих» коммитов.
    private func makeSetup() async throws -> (repo: TestRepository, remote: TestRepository, other: URL, model: BranchesModel) {
        let remote = try TestRepository(bare: true)
        let repo = try TestRepository()
        try repo.write("a.txt", "a\n")
        try repo.commitAll("initial")
        try repo.git(["remote", "add", "origin", remote.url.path])
        let repository = Repository(root: repo.root, git: repo.client)
        let model = BranchesModel(repository: repository)
        await repository.refresh()
        let first = await push(model)
        #expect(first.failure == nil && model.notice == "Pushed 1 commit to origin/main")
        let other = repo.url.deletingLastPathComponent().appendingPathComponent("other")
        try repo.git(["clone", "-q", remote.url.path, other.path], in: repo.url.deletingLastPathComponent())
        return (repo, remote, other, model)
    }

    @Test func pushUpdateAndRemoteCheckout() async throws {
        let (repo, _, other, model) = try await makeSetup()
        let repository = model.repository
        #expect(repository.status?.branch.upstream == "origin/main")

        // Чужой коммит в main и новая ветка topic на remote.
        try "b\n".write(to: other.appendingPathComponent("b.txt"), atomically: true, encoding: .utf8)
        try repo.git(["add", "b.txt"], in: other)
        try repo.git(["commit", "-q", "-m", "other"], in: other)
        try repo.git(["push", "-q"], in: other)
        try repo.git(["push", "-q", "origin", "main:topic"], in: other)

        await model.updateProject()
        #expect(model.failure == nil)
        #expect(model.notice == "Updated main from origin/main: 1 commit")
        #expect(try repo.read("b.txt") == "b\n")

        let topic = try #require(model.list.remote.first { $0.name == "origin/topic" })
        await model.checkout(topic)
        #expect(repository.status?.branch.name == "topic")
        #expect(repository.status?.branch.upstream == "origin/topic")

        // Локальный коммит и push в существующий upstream.
        try repo.write("c.txt", "c\n")
        try repo.commitAll("local")
        await repository.refresh()
        let dialog = await push(model)
        #expect(dialog.failure == nil && model.notice == "Pushed 1 commit to origin/topic")

        // Удаление remote-ветки.
        let remoteTopic = try #require(model.list.remote.first { $0.name == "origin/topic" })
        await model.delete(remoteTopic)
        #expect(model.failure == nil)
        #expect(!model.list.remote.contains { $0.name == "origin/topic" })
    }

    @Test func createRenameDeleteMergeLocally() async throws {
        let (repo, _, _, model) = try await makeSetup()
        let repository = model.repository

        await model.createBranch("feature")
        #expect(repository.status?.branch.name == "feature")
        try repo.write("f.txt", "f\n")
        try repo.commitAll("feature work")
        await repository.refresh()

        let feature = try #require(model.list.localBranch(named: "feature"))
        await model.rename(feature, to: "feature-2")
        #expect(model.failure == nil && repository.status?.branch.name == "feature-2")

        // Новая ветка без upstream пушится с --set-upstream; после переименования окно Push по
        // умолчанию идёт в ветку upstream.
        await model.createBranch("pushed")
        let created = await push(model)
        #expect(created.failure == nil && repository.status?.branch.upstream == "origin/pushed")
        let pushed = try #require(model.list.localBranch(named: "pushed"))
        await model.rename(pushed, to: "pushed-2")
        let afterRename = PushDialogModel(
            repository: repository, projectName: "p", settings: PushSettingsModel(),
            fileListMode: CommitFileListViewModeModel())
        await afterRename.load()
        #expect(afterRename.targetBranch == "pushed" && afterRename.targetExists && afterRename.nothingToPush)

        // Ветка от remote-ветки не отслеживает её.
        let originMain = try #require(model.list.remote.first { $0.name == "origin/main" })
        await model.createBranch("from-remote", from: originMain, checkout: false)
        #expect(model.failure == nil && model.list.localBranch(named: "from-remote")?.ref.upstream == nil)

        let main = try #require(model.list.localBranch(named: "main"))
        await model.checkout(main)
        let renamed = try #require(model.list.localBranch(named: "feature-2"))
        await model.delete(renamed)
        #expect(model.unmergedBranch == renamed && model.failure == nil)

        await model.mergeIntoCurrent(renamed)
        #expect(try model.failure == nil && repo.read("f.txt") == "f\n")
        await model.delete(renamed)
        #expect(model.unmergedBranch == nil && model.list.localBranch(named: "feature-2") == nil)
    }

    @Test func gitErrorsReachTheUserAsReadableFailures() async throws {
        let (repo, _, other, model) = try await makeSetup()

        // Расхождение с remote: push отклонён.
        try "x\n".write(to: other.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        try repo.git(["commit", "-q", "-am", "other"], in: other)
        try repo.git(["push", "-q"], in: other)
        try repo.write("a.txt", "mine\n")
        try repo.commitAll("mine")
        try repo.git(["fetch", "-q"])
        await model.repository.refresh()
        let rejected = await push(model)
        #expect(rejected.failure?.kind == .pushRejected)
        #expect(rejected.failure?.explanation.contains("Update the project") == true)
        #expect(!rejected.isFinished && rejected.behindWarning != nil)

        // Update Project упирается в конфликт.
        await model.updateProject()
        #expect(model.failure?.kind == .conflicts)
        #expect(model.repository.operation == .merge)
        try await model.repository.control(.merge, .abort)

        // Rebase на несуществующую ревизию — общая ошибка git с её текстом.
        let entry = BranchEntry(
            ref: Ref(fullName: "refs/heads/missing", kind: .localBranch, target: ObjectID("0")), kind: .local)
        await model.rebaseCurrent(onto: entry)
        #expect(model.failure?.title == "Rebase failed")
        #expect(model.failure?.details.isEmpty == false)
    }

    @Test func notFullyMergedIsClassified() {
        let error = GitErrorClassifier.classify(
            arguments: ["branch", "-d", "x"], exitCode: 1, stdout: "",
            stderr: "error: the branch 'x' is not fully merged.\nhint: If you are sure you want to delete it, run 'git branch -D x'")
        #expect(error.kind == .branchNotFullyMerged)
    }
}
