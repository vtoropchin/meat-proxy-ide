import Core
import Foundation
import Testing
@testable import Git

/// Коммит панели на настоящем git: выбранное уходит в коммит, индекс пользователя не портится.
@Suite struct ChangeSetCommitTests {
    private static func lines(_ count: Int, change: (Int) -> String? = { "line \($0)" }) -> String {
        (1...count).compactMap { change($0) }.joined(separator: "\n") + "\n"
    }

    /// Две правки файла f.txt: строка 3 заменена, после строки 28 добавлена строка.
    private static let edited = lines(30) { number in
        switch number {
        case 3: "line three"
        case 28: "line 28\nadded"
        default: "line \(number)"
        }
    }

    private static func document(_ repo: TestRepository, _ path: RepoPath) async throws -> DiffDocument {
        guard case .document(let document) = try await DiffLoader.load(.workingTree(path), using: repo.client) else {
            throw TestRepository.SetupError(command: "diff", output: "no changes in \(path)")
        }
        return document
    }

    private static func firstBlock(of document: DiffDocument) -> DiffSelection {
        var selection = DiffSelection()
        selection.set(block: 0, selected: true, in: document)
        return selection
    }

    private static func indexBytes(_ repo: TestRepository) throws -> Data {
        try Data(contentsOf: repo.url.appendingPathComponent(".git/index"))
    }

    @Test func selectedLinesAreCommittedAndUserIndexKeepsOtherEntries() async throws {
        let repo = try TestRepository()
        try repo.write("f.txt", Self.lines(30))
        try repo.write("s.txt", "staged base\n")
        try repo.commitAll("base")
        try repo.write("f.txt", Self.edited)
        // Пользователь в терминале проиндексировал s.txt и правил его дальше.
        try repo.write("s.txt", "staged by user\n")
        try repo.git(["add", "s.txt"])
        try repo.write("s.txt", "staged by user\nand edited later\n")
        let stagedEntry = try repo.git(["ls-files", "-s", "--", "s.txt"])

        let document = try await Self.document(repo, "f.txt")
        let patch = try #require(try Self.firstBlock(of: document).indexPatch(for: document))
        let id = try await repo.client.commit(
            CommitChangeSet(files: [CommitChangeSet.File(path: "f.txt", content: .patch(patch))]),
            message: "Partial", options: CommitOptions())

        #expect(id.hex == (try repo.head()))
        let committed = try repo.git(["show", "HEAD:f.txt"])
        #expect(committed.contains("line three") && !committed.contains("added"))
        // Рабочее дерево не тронуто, невыбранная правка осталась незакоммиченной.
        #expect(try repo.read("f.txt") == Self.edited)
        #expect(try repo.git(["diff", "--", "f.txt"]).contains("+added"))
        // Индекс: f.txt совпадает с новым HEAD, s.txt — как проиндексировал пользователь.
        #expect(try repo.git(["diff", "--cached", "--name-only"]) == "s.txt\n")
        #expect(try repo.git(["ls-files", "-s", "--", "s.txt"]) == stagedEntry)
        #expect(try repo.git(["show", "HEAD:s.txt"]) == "staged base\n")
    }

    @Test func failingHookLeavesIndexAndHeadUntouched() async throws {
        let repo = try TestRepository()
        try repo.write("f.txt", Self.lines(30))
        try repo.write("s.txt", "base\n")
        try repo.commitAll("base")
        try repo.write("f.txt", Self.edited)
        try repo.write("s.txt", "staged\n")
        try repo.git(["add", "s.txt"])
        let hook = repo.url.appendingPathComponent(".git/hooks/pre-commit")
        try "#!/bin/sh\necho 'lint failed' >&2\nexit 1\n".write(to: hook, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hook.path)
        let index = try Self.indexBytes(repo)
        let head = try repo.head()

        await #expect(throws: GitError.self) {
            try await repo.client.commit(
                CommitChangeSet(files: [CommitChangeSet.File(path: "f.txt")]), message: "Blocked", options: CommitOptions())
        }
        #expect(try Self.indexBytes(repo) == index)
        #expect(try repo.head() == head)
        #expect(try repo.read("f.txt") == Self.edited)
    }

    @Test func wholeFilesCoverUntrackedDeletedAndRenamed() async throws {
        let repo = try TestRepository()
        try repo.write("keep.txt", "keep\n")
        try repo.write("gone.txt", "gone\n")
        try repo.write("old.txt", "rename me\n")
        try repo.commitAll("base")
        try FileManager.default.removeItem(at: repo.url.appendingPathComponent("gone.txt"))
        try repo.git(["mv", "old.txt", "new.txt"])
        try repo.write("added.txt", "new file\n")
        try repo.write("other.txt", "not selected\n")

        let client = repo.client
        let status = try await client.status()
        let rename = try #require(status.entries.first { $0.path == "new.txt" })
        #expect(rename.originalPath == "old.txt")
        try await client.commit(
            CommitChangeSet(files: [
                CommitChangeSet.File(path: "added.txt"), CommitChangeSet.File(path: "gone.txt"),
                CommitChangeSet.File(path: "new.txt", originalPath: "old.txt"),
            ]),
            message: "Files", options: CommitOptions())

        #expect(try repo.git(["ls-tree", "--name-only", "HEAD"]) == "added.txt\nkeep.txt\nnew.txt\n")
        #expect(try repo.git(["status", "--porcelain"]) == "?? other.txt\n")
    }

    @Test func firstCommitInEmptyRepository() async throws {
        let repo = try TestRepository()
        try repo.write("a.txt", "a\n")
        try repo.write("b.txt", "b\n")
        try await repo.client.commit(
            CommitChangeSet(files: [CommitChangeSet.File(path: "a.txt")]), message: "Initial", options: CommitOptions())
        #expect(try repo.git(["ls-tree", "--name-only", "HEAD"]) == "a.txt\n")
        #expect(try repo.git(["status", "--porcelain"]) == "?? b.txt\n")
    }

    @Test func amendWithoutFilesRewritesMessageOnly() async throws {
        let repo = try TestRepository()
        try repo.write("a.txt", "a\n")
        try repo.commitAll("first")
        try repo.write("a.txt", "a2\n")
        try repo.commitAll("typo")
        let parent = try repo.git(["rev-parse", "HEAD~1"])
        let tree = try repo.git(["rev-parse", "HEAD^{tree}"])
        try repo.write("a.txt", "dirty\n")

        try await repo.client.commit(CommitChangeSet(), message: "Fixed message", options: CommitOptions(amend: true))
        #expect(try repo.git(["log", "-1", "--format=%s"]) == "Fixed message\n")
        #expect(try repo.git(["rev-parse", "HEAD~1"]) == parent)
        #expect(try repo.git(["rev-parse", "HEAD^{tree}"]) == tree)
        #expect(try repo.read("a.txt") == "dirty\n")
    }

    /// Приёмка: часть изменений → Commit and Push в локальный bare-remote, без терминала.
    @MainActor
    @Test func panelCommitsPartOfChangesAndPushesToLocalRemote() async throws {
        let repo = try TestRepository()
        let remote = try TestRepository(bare: true)
        try repo.write("f.txt", Self.lines(30))
        try repo.write("s.txt", "base\n")
        try repo.commitAll("base")
        try repo.git(["remote", "add", "origin", remote.url.path])
        try repo.write("f.txt", Self.edited)
        try repo.write("s.txt", "user staged\n")
        try repo.git(["add", "s.txt"])
        try repo.write("u.txt", "unversioned\n")
        let stagedEntry = try repo.git(["ls-files", "-s", "--", "s.txt"])

        let repository = Repository(root: repo.root, git: repo.client)
        await repository.refresh()
        let workflow = CommitWorkflow(repository: repository, historyStore: InMemoryCommitMessageHistoryStore())
        #expect(workflow.inclusion.included == ["f.txt", "s.txt"])
        // Пользователь снимает s.txt и во вьюере оставляет у f.txt только первый блок.
        workflow.setIncluded(["s.txt"], false)
        let document = try await Self.document(repo, "f.txt")
        workflow.applyDiffSelection(.lines(Self.firstBlock(of: document)), document: document, for: "f.txt")
        #expect(workflow.inclusion.state(of: "f.txt") == .mixed)
        workflow.message = "Partial change"
        await workflow.commit(push: true)

        let head = try repo.head()
        #expect(workflow.outcome == .committedAndPushed(ObjectID(head)))
        #expect(try remote.git(["rev-parse", "refs/heads/main"]).trimmingCharacters(in: .whitespacesAndNewlines) == head)
        let pushed = try remote.git(["show", "main:f.txt"])
        #expect(pushed.contains("line three") && !pushed.contains("added"))
        #expect(try remote.git(["show", "main:s.txt"]) == "base\n")
        #expect(try repo.git(["rev-parse", "--abbrev-ref", "main@{upstream}"]) == "origin/main\n")
        #expect(try repo.git(["ls-files", "-s", "--", "s.txt"]) == stagedEntry)
        #expect(try repo.git(["status", "--porcelain"]) == " M f.txt\nM  s.txt\n?? u.txt\n")
        // После коммита оставшийся блок снова в дереве, выбран целиком.
        #expect(workflow.inclusion.state(of: "f.txt") == .on)

        // Второй коммит: upstream уже есть.
        workflow.message = "Rest"
        await workflow.commit(push: true)
        #expect(try remote.git(["show", "main:f.txt"]) == Self.edited)
        #expect(try repo.git(["status", "--porcelain"]) == "M  s.txt\n?? u.txt\n")
        #expect(workflow.history.messages == ["Rest", "Partial change"])
    }
}
