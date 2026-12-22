import Core
import Foundation
import Testing
@testable import Git

/// Push из окна Push Commits поверх настоящего git: remote — локальный bare-репозиторий.
@MainActor
@Suite struct PushIntegrationTests {
    private struct Setup {
        let repo: TestRepository
        let remote: TestRepository
        let repository: Repository
    }

    /// main с одним коммитом, запушенным в `origin` с upstream.
    private func makeSetup() async throws -> Setup {
        let remote = try TestRepository(bare: true)
        let repo = try TestRepository()
        try repo.write("a.txt", "a\n")
        try repo.commitAll("initial")
        try repo.git(["remote", "add", "origin", remote.url.path])
        try repo.git(["push", "-q", "-u", "origin", "main"])
        let repository = Repository(root: repo.root, git: repo.client)
        await repository.refresh()
        return Setup(repo: repo, remote: remote, repository: repository)
    }

    private func dialog(
        _ setup: Setup, settings: PushSettingsModel = PushSettingsModel(), onPushed: @escaping @MainActor (String) -> Void = { _ in }
    ) async -> PushDialogModel {
        let model = PushDialogModel(
            repository: setup.repository, projectName: "p", settings: settings,
            fileListMode: CommitFileListViewModeModel(), onPushed: onPushed, sleep: { _ in })
        await model.load()
        await model.waitUntilLoaded()
        return model
    }

    private func remoteHead(_ setup: Setup, _ branch: String = "main") throws -> String {
        try setup.remote.git(["rev-parse", "refs/heads/\(branch)"]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: Коммиты и цель (C2)

    @Test func listsOutgoingCommitsFilesAndNothingToPush() async throws {
        let setup = try await makeSetup()
        let clean = await dialog(setup)
        #expect(clean.nothingToPush && !clean.canPush && clean.targetExists)

        try setup.repo.write("b.txt", "b\n")
        try setup.repo.write("dir/c.txt", "c\n")
        try setup.repo.commitAll("add b and c")
        try setup.repo.write("a.txt", "a2\n")
        try setup.repo.commitAll("change a")
        await setup.repository.refresh()
        let model = await dialog(setup)
        #expect(model.commits.map(\.subject) == ["change a", "add b and c"])
        // Строка ветки: файлы всего диапазона origin/main...HEAD.
        #expect(model.files.files?.map(\.path.rawValue).sorted() == ["a.txt", "b.txt", "dir/c.txt"])
        model.select(.commit(model.commits[1].id))
        await model.waitUntilLoaded()
        #expect(model.files.files?.map(\.path.rawValue).sorted() == ["b.txt", "dir/c.txt"])
        #expect(model.selectedCommit?.subject == "add b and c")
        let source = try #require(model.diffTab(for: "b.txt")?.source(in: nil))
        #expect(source == .commit(model.commits[1].id, "b.txt"))
    }

    @Test func branchWithoutUpstreamListsCommitsNotOnTheRemote() async throws {
        let setup = try await makeSetup()
        try setup.repo.git(["switch", "-q", "-c", "feature"])
        try setup.repo.write("f.txt", "f\n")
        try setup.repo.commitAll("feature work")
        await setup.repository.refresh()
        let model = await dialog(setup)
        #expect(model.branchName == "feature" && model.targetBranch == "feature")
        #expect(model.commits.map(\.subject) == ["feature work"], "initial уже на remote")
        #expect(!model.targetExists && !model.hasUpstream)
        #expect(model.files.files?.map(\.path.rawValue) == ["f.txt"])
        // Диапазон новой ветки — от родителя самого старого исходящего коммита.
        await model.push()
        #expect(model.failure == nil && model.isFinished)
        #expect(try remoteHead(setup, "feature") == (try setup.repo.head()))
        #expect(setup.repository.status?.branch.upstream == "origin/feature")
    }

    @Test func pushToDifferentTargetUsesRefspecWithoutTouchingUpstream() async throws {
        let setup = try await makeSetup()
        try setup.repo.write("b.txt", "b\n")
        try setup.repo.commitAll("work")
        await setup.repository.refresh()
        var notice: String?
        let model = await dialog(setup) { notice = $0 }
        model.targetBranch = "topic"
        await model.waitUntilLoaded()
        #expect(!model.targetExists)
        await model.push()
        #expect(model.failure == nil)
        #expect(try remoteHead(setup, "topic") == (try setup.repo.head()))
        #expect(try remoteHead(setup, "main") != (try setup.repo.head()), "main на remote не тронут")
        #expect(setup.repository.status?.branch.upstream == "origin/main", "у ветки уже был upstream")
        #expect(notice == "Pushed 1 commit to origin/topic")
    }

    @Test func behindRemoteWarnsAndRejectedPushStaysInTheWindow() async throws {
        let setup = try await makeSetup()
        let other = setup.repo.url.deletingLastPathComponent().appendingPathComponent("other")
        try setup.repo.git(["clone", "-q", setup.remote.url.path, other.path], in: setup.repo.url.deletingLastPathComponent())
        try "x\n".write(to: other.appendingPathComponent("x.txt"), atomically: true, encoding: .utf8)
        try setup.repo.git(["add", "x.txt"], in: other)
        try setup.repo.git(["commit", "-q", "-m", "other"], in: other)
        try setup.repo.git(["push", "-q"], in: other)
        try setup.repo.write("m.txt", "m\n")
        try setup.repo.commitAll("mine")
        try setup.repo.git(["fetch", "-q"])
        await setup.repository.refresh()
        let model = await dialog(setup)
        #expect(model.behindWarning == "1 commit on the remote is not in the local branch")
        await model.push()
        #expect(model.failure?.kind == .pushRejected && !model.isFinished)
    }

    // MARK: Force Push (C4)

    @Test func forcePushIsForceWithLease() async throws {
        let setup = try await makeSetup()
        try setup.repo.git(["switch", "-q", "-c", "feature"])
        try setup.repo.write("f.txt", "1\n")
        try setup.repo.commitAll("feature")
        try setup.repo.git(["push", "-q", "-u", "origin", "feature"])
        // Переписанная история: обычный push отклоняется, Force Push проходит.
        try setup.repo.write("f.txt", "2\n")
        try setup.repo.git(["commit", "-q", "--amend", "-a", "-m", "feature amended"])
        await setup.repository.refresh()
        let plain = await dialog(setup)
        await plain.push()
        #expect(plain.failure?.kind == .pushRejected && !plain.isFinished)

        let forced = await dialog(setup)
        #expect(forced.canForcePush)
        await forced.push(force: true)
        #expect(forced.failure == nil && forced.isFinished)
        #expect(try remoteHead(setup, "feature") == (try setup.repo.head()))
    }

    @Test func forceWithLeaseRefusesWhenTheRemoteMovedAfterLastFetch() async throws {
        let setup = try await makeSetup()
        try setup.repo.git(["switch", "-q", "-c", "feature"])
        try setup.repo.write("f.txt", "1\n")
        try setup.repo.commitAll("feature")
        try setup.repo.git(["push", "-q", "-u", "origin", "feature"])
        // Кто-то запушил в feature, а мы не делали fetch: --force-with-lease не затирает чужой коммит.
        let other = setup.repo.url.deletingLastPathComponent().appendingPathComponent("other")
        try setup.repo.git(["clone", "-q", "-b", "feature", setup.remote.url.path, other.path], in: setup.repo.url.deletingLastPathComponent())
        try "y\n".write(to: other.appendingPathComponent("y.txt"), atomically: true, encoding: .utf8)
        try setup.repo.git(["add", "y.txt"], in: other)
        try setup.repo.git(["commit", "-q", "-m", "theirs"], in: other)
        try setup.repo.git(["push", "-q"], in: other)
        let theirs = try remoteHead(setup, "feature")
        try setup.repo.write("f.txt", "2\n")
        try setup.repo.git(["commit", "-q", "--amend", "-a", "-m", "mine"])
        await setup.repository.refresh()
        let model = await dialog(setup)
        await model.push(force: true)
        #expect(model.failure != nil && !model.isFinished)
        #expect(try remoteHead(setup, "feature") == theirs)
    }

    @Test func forcePushToProtectedBranchNeverReachesGit() async throws {
        let setup = try await makeSetup()
        try setup.repo.write("f.txt", "1\n")
        try setup.repo.commitAll("more")
        try setup.repo.git(["push", "-q"])
        try setup.repo.git(["commit", "-q", "--amend", "-m", "more amended"])
        await setup.repository.refresh()
        let before = try remoteHead(setup)
        let model = await dialog(setup)
        #expect(model.isTargetProtected && !model.canForcePush)
        await model.push(force: true)
        #expect(try remoteHead(setup) == before && !model.isFinished && model.failure == nil)
    }

    // MARK: Теги (C5)

    @Test func pushTagsAllSendsEveryTagAndCurrentBranchOnlyAnnotatedOnes() async throws {
        let setup = try await makeSetup()
        try setup.repo.git(["tag", "light-old"])
        try setup.repo.write("b.txt", "b\n")
        try setup.repo.commitAll("release")
        try setup.repo.git(["tag", "-a", "v1", "-m", "release v1"])
        try setup.repo.git(["tag", "light-new"])
        await setup.repository.refresh()

        let settings = PushSettingsModel()
        settings.tags = PushTagsChoice(isEnabled: true, mode: .currentBranch)
        let current = await dialog(setup, settings: settings)
        await current.push()
        #expect(current.failure == nil)
        var tags = try setup.remote.git(["tag", "--list"]).split(separator: "\n").map(String.init)
        #expect(tags == ["v1"], "--follow-tags: только аннотированные теги отправленных коммитов")

        try setup.repo.write("c.txt", "c\n")
        try setup.repo.commitAll("next")
        await setup.repository.refresh()
        settings.tags = PushTagsChoice(isEnabled: true, mode: .all)
        let all = await dialog(setup, settings: settings)
        await all.push()
        #expect(all.failure == nil)
        tags = try setup.remote.git(["tag", "--list"]).split(separator: "\n").map(String.init).sorted()
        #expect(tags == ["light-new", "light-old", "v1"])
    }

    @Test func tagsOffByDefaultSendNoTags() async throws {
        let setup = try await makeSetup()
        try setup.repo.write("b.txt", "b\n")
        try setup.repo.commitAll("work")
        try setup.repo.git(["tag", "-a", "v2", "-m", "v2"])
        await setup.repository.refresh()
        let model = await dialog(setup)
        await model.push()
        #expect(model.failure == nil)
        #expect(try setup.remote.git(["tag", "--list"]).isEmpty)
    }

    @Test func adapterPassesFollowTagsAndForceWithLeaseToGit() async throws {
        let setup = try await makeSetup()
        try setup.repo.write("b.txt", "b\n")
        try setup.repo.commitAll("work")
        try setup.repo.git(["tag", "-a", "v3", "-m", "v3"])
        try await setup.repo.client.push(PushOptions(remote: "origin", refspec: "main:main", followTags: true))
        #expect(try setup.remote.git(["tag", "--list"]) == "v3\n")
        try setup.repo.git(["commit", "-q", "--amend", "-m", "amended"])
        await #expect(throws: GitError.self) {
            try await setup.repo.client.push(PushOptions(remote: "origin", refspec: "main:main"))
        }
        try await setup.repo.client.push(PushOptions(remote: "origin", refspec: "main:main", forceWithLease: true))
        #expect(try remoteHead(setup) == (try setup.repo.head()))
    }
}
