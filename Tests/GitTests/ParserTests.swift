import Core
import Testing
@testable import Git

private func bytes(_ text: String) -> [UInt8] { Array(text.utf8) }

@Suite struct StatusParserTests {
    @Test func parsesBranchHeadersAndAllEntryKinds() throws {
        let output = [
            "# branch.oid 1111111111111111111111111111111111111111",
            "# branch.head main",
            "# branch.upstream origin/main",
            "# branch.ab +2 -1",
            "1 .M N... 100644 100644 100644 aaaa bbbb src/file with space.swift",
            "1 A. N... 000000 100644 100644 0000 cccc new.txt",
            "2 R. N... 100644 100644 100644 dddd dddd R100 renamed.txt", "old name.txt",
            "u UU N... 100644 100644 100644 100644 e1 e2 e3 conflict.txt",
            "1 .M S.M. 160000 160000 160000 ffff ffff vendor/sub",
            "? untracked file.txt",
            "! ignored.log",
        ].joined(separator: "\0") + "\0"

        let status = try StatusParser.parse(bytes(output))

        #expect(status.branch == BranchStatus(
            head: ObjectID("1111111111111111111111111111111111111111"), name: "main",
            upstream: "origin/main", ahead: 2, behind: 1))
        #expect(status.entries == [
            StatusEntry(path: "src/file with space.swift", workTree: .modified),
            StatusEntry(path: "new.txt", index: .added),
            StatusEntry(path: "renamed.txt", originalPath: "old name.txt", index: .renamed),
            StatusEntry(path: "conflict.txt", kind: .conflicted(.bothModified)),
            StatusEntry(path: "vendor/sub", workTree: .modified, isSubmodule: true),
            StatusEntry(path: "untracked file.txt", kind: .untracked),
            StatusEntry(path: "ignored.log", kind: .ignored),
        ])
        #expect(status.staged.map(\.path) == ["new.txt", "renamed.txt"])
        #expect(status.unstaged.map(\.path) == ["src/file with space.swift", "vendor/sub", "untracked file.txt"])
        #expect(status.conflicted.map(\.path) == ["conflict.txt"])
    }

    @Test func initialRepositoryAndDetachedHead() throws {
        let initial = try StatusParser.parse(bytes("# branch.oid (initial)\0# branch.head main\0"))
        #expect(initial.branch.head == nil)
        #expect(initial.branch.name == "main")
        #expect(!initial.hasChanges)

        let detached = try StatusParser.parse(bytes("# branch.oid abc\0# branch.head (detached)\0"))
        #expect(detached.branch.isDetached)
    }

    @Test func goneUpstreamHasNoCounts() throws {
        let status = try StatusParser.parse(bytes("# branch.oid abc\0# branch.head f\0# branch.upstream origin/f\0"))
        #expect(status.branch.upstream == "origin/f")
        #expect(status.branch.ahead == nil)
    }

    @Test func malformedEntryThrows() {
        #expect(throws: GitError.self) { try StatusParser.parse(bytes("1 .M broken\0")) }
    }
}

@Suite struct DiffParserTests {
    @Test func parsesModifiedFileWithHunksAndLineNumbers() throws {
        let output = """
            diff --git a/src/a.swift b/src/a.swift
            index 1111111..2222222 100644
            --- a/src/a.swift
            +++ b/src/a.swift
            @@ -1,3 +1,4 @@ struct A {
             one
            -two
            +TWO
            +three
             four
            @@ -10 +11,0 @@
            -gone

            """
        let files = try DiffParser.parse(bytes(output))
        #expect(files.count == 1)
        let file = try #require(files.first)
        #expect(file.oldPath == "src/a.swift")
        #expect(file.newPath == "src/a.swift")
        #expect(file.change == .modified)
        #expect(file.oldMode == "100644")
        #expect(file.hunks.count == 2)
        let hunk = file.hunks[0]
        #expect(hunk.section == "struct A {")
        #expect(hunk.lines.map(\.kind) == [.context, .removed, .added, .added, .context])
        #expect(hunk.lines.map(\.text) == ["one", "two", "TWO", "three", "four"])
        #expect(hunk.lines.map(\.oldLine) == [1, 2, nil, nil, 3])
        #expect(hunk.lines.map(\.newLine) == [1, nil, 2, 3, 4])
        #expect(file.hunks[1].oldCount == 1 && file.hunks[1].newCount == 0)
        #expect(file.hunks[1].lines.first?.oldLine == 10)
    }

    @Test func parsesAddedDeletedRenamedBinaryAndNoNewline() throws {
        let output = """
            diff --git a/new.txt b/new.txt
            new file mode 100644
            index 0000000..3333333
            --- /dev/null
            +++ b/new.txt
            @@ -0,0 +1 @@
            +hello
            \\ No newline at end of file
            diff --git a/old.txt b/old.txt
            deleted file mode 100644
            index 4444444..0000000
            --- a/old.txt
            +++ /dev/null
            @@ -1 +0,0 @@
            -bye
            diff --git a/from name.txt b/to name.txt
            similarity index 100%
            rename from from name.txt
            rename to to name.txt
            diff --git a/image.png b/image.png
            index 5555555..6666666 100644
            Binary files a/image.png and b/image.png differ
            diff --git "a/tab\\there.txt" "b/tab\\there.txt"
            old mode 100644
            new mode 100755

            """
        let files = try DiffParser.parse(bytes(output))
        #expect(files.count == 5)
        #expect(files[0].change == .added && files[0].oldPath == nil && files[0].newPath == "new.txt")
        #expect(files[0].hunks[0].lines[0].missingNewline)
        #expect(files[1].change == .deleted && files[1].newPath == nil && files[1].oldPath == "old.txt")
        #expect(files[2].change == .renamed && files[2].oldPath == "from name.txt" && files[2].newPath == "to name.txt")
        #expect(files[2].hunks.isEmpty)
        #expect(files[3].isBinary && files[3].path == "image.png")
        #expect(files[4].path == "tab\there.txt" && files[4].oldMode == "100644" && files[4].newMode == "100755")
    }

    @Test func skipsCombinedDiffOfConflictedFile() throws {
        let output = """
            diff --cc conflict.txt
            index 1,2..0000000
            --- a/conflict.txt
            +++ b/conflict.txt
            @@@ -1,1 -1,1 +1,5 @@@
            ++<<<<<<< HEAD
            diff --git a/ok.txt b/ok.txt
            index 1..2 100644
            --- a/ok.txt
            +++ b/ok.txt
            @@ -1 +1 @@
            -a
            +b

            """
        let files = try DiffParser.parse(bytes(output))
        #expect(files.map(\.path) == ["ok.txt"])
    }

    @Test func hunkHeaderDefaults() {
        #expect(DiffParser.parseHunkHeader("@@ -5 +7,2 @@")
            == .init(oldStart: 5, oldCount: 1, newStart: 7, newCount: 2, section: ""))
        #expect(DiffParser.parseHunkHeader("not a header") == nil)
    }

    @Test func truncatedHunkThrows() {
        #expect(throws: GitError.self) {
            try DiffParser.parse(bytes("diff --git a/x b/x\n--- a/x\n+++ b/x\n@@ -1,3 +1,3 @@\n a\n"))
        }
    }
}

@Suite struct HistoryParserTests {
    @Test func parsesCommitsWithParentsAndMultilineBody() throws {
        let commit1 = ["aaa", "bbb ccc", "Ann", "ann@x", "100", "Bob", "bob@x", "200", "Merge", "line 1\nline 2\n", "Merge\n\nline 1\nline 2\n"]
        let commit2 = ["bbb", "", "Ann", "ann@x", "50", "Ann", "ann@x", "60", "Root", "", "Root\n"]
        let output = commit1.map { $0 + "\0" }.joined() + "\n" + commit2.map { $0 + "\0" }.joined() + "\n"
        let commits = try LogParser.parse(bytes(output))
        #expect(commits.count == 2)
        #expect(commits[0].id == ObjectID("aaa"))
        #expect(commits[0].parents == [ObjectID("bbb"), ObjectID("ccc")])
        #expect(commits[0].isMerge)
        #expect(commits[0].committer == Signature(name: "Bob", email: "bob@x", timestamp: 200))
        #expect(commits[0].body == "line 1\nline 2")
        #expect(commits[1].parents.isEmpty)
        #expect(commits[0].subjectParagraph == nil, "однострочный заголовок не хранится второй раз")
        #expect(try LogParser.parse([]).isEmpty)
    }

    @Test func subjectParagraphKeepsLinesOfMultilineFirstParagraph() {
        func paragraph(_ raw: String) -> String? {
            Array(raw.utf8).withUnsafeBufferPointer { LogParser.subjectParagraph($0) }
        }
        #expect(paragraph("fix: first line\nsecond line\n\nbody\n") == "fix: first line\nsecond line")
        #expect(paragraph("\n\none  \ntwo\nthree\n   \nbody") == "one\ntwo\nthree")
        #expect(paragraph("single\n\nbody\nmore\n") == nil)
        #expect(paragraph("single\n") == nil)
        #expect(paragraph("") == nil)
    }

    /// Бюджет памяти лога: хеш родителя и коммита, почта автора — одна строка, а не копии.
    @Test func repeatedValuesShareStorage() throws {
        let child = String(repeating: "c", count: 40)
        let parent = String(repeating: "p", count: 40)
        let email = "someone.with.long.address@example.invalid"
        let commit1 = [child, parent, "Ann", email, "100", "Ann", email, "200", "Subject", "", "Subject\n"]
        let commit2 = [parent, "", "Ann", email, "50", "Ann", email, "60", "Root", "", "Root\n"]
        let output = commit1.map { $0 + "\0" }.joined() + "\n" + commit2.map { $0 + "\0" }.joined() + "\n"
        let commits = try LogParser.parse(bytes(output))
        func storage(_ string: String) -> UnsafeRawPointer? {
            string.utf8.withContiguousStorageIfAvailable { UnsafeRawPointer($0.baseAddress) } ?? nil
        }
        #expect(commits.map(\.id) == [ObjectID(child), ObjectID(parent)])
        #expect(storage(commits[0].parents[0].hex) == storage(commits[1].id.hex))
        #expect(storage(commits[0].author.email) == storage(commits[1].committer.email))
        #expect(commits[1].author.email == email)
    }

    @Test func incompleteLogOutputThrows() throws {
        #expect(throws: GitError.self) { try LogParser.parse(bytes("aaa\0bbb\0")) }
        #expect(throws: GitError.self) {
            try LogParser.parse(bytes(Array(repeating: "x\0", count: 11).joined() + "\nextra"))
        }
        #expect(try LogParser.parse(bytes(Array(repeating: "x\0", count: 11).joined())).count == 1)
    }

    @Test func parsesRefsWithTrackingAndPeeledTags() throws {
        let lines = [
            ["refs/heads/main", "aaa", "", "refs/remotes/origin/main", "ahead 1, behind 2", "*", ""],
            ["refs/heads/gone", "bbb", "", "refs/remotes/origin/gone", "gone", " ", ""],
            ["refs/heads/synced", "bbb", "", "refs/remotes/origin/synced", "", " ", ""],
            ["refs/remotes/origin/HEAD", "aaa", "", "", "", " ", "refs/remotes/origin/main"],
            ["refs/remotes/origin/main", "ccc", "", "", "", " ", ""],
            ["refs/tags/v1", "ddd", "aaa", "", "", " ", ""],
        ]
        let refs = try RefParser.parse(bytes(lines.map { $0.joined(separator: "\0") }.joined(separator: "\n") + "\n"))
        #expect(refs.map(\.shortName) == ["main", "gone", "synced", "origin/main", "v1"])
        #expect(refs[0].isHead && refs[0].ahead == 1 && refs[0].behind == 2 && refs[0].kind == .localBranch)
        #expect(refs[1].upstreamGone && refs[1].ahead == nil)
        #expect(refs[2].ahead == 0 && refs[2].behind == 0)
        #expect(refs[3].kind == .remoteBranch)
        #expect(refs[4].kind == .tag && refs[4].commit == ObjectID("aaa"))
    }

    @Test func parsesRemotes() {
        let output = """
            origin\tgit@github.com:me/app.git (fetch)
            origin\tgit@github.com:me/app.git (push)
            mirror\thttps://gitlab.com/me/app.git (fetch)
            mirror\tssh://push.example/app.git (push)

            """
        #expect(RemoteParser.parse(bytes(output)) == [
            Remote(name: "origin", fetchURL: "git@github.com:me/app.git", pushURL: "git@github.com:me/app.git"),
            Remote(name: "mirror", fetchURL: "https://gitlab.com/me/app.git", pushURL: "ssh://push.example/app.git"),
        ])
    }
}

@Suite struct GitTextTests {
    @Test func unquotesCStylePaths() {
        #expect(GitText.unquotePath(bytes("\"a\\tb\\\"c\\\\d\"")).utf8String == "a\tb\"c\\d")
        #expect(GitText.unquotePath(bytes("\"\\303\\251.txt\"")).utf8String == "é.txt")
        #expect(GitText.unquotePath(bytes("plain name")).utf8String == "plain name")
    }
}

@Suite struct GitErrorClassifierTests {
    @Test(arguments: [
        ("fatal: not a git repository (or any of the parent directories): .git", GitError.Kind.notARepository),
        ("fatal: could not read Username for 'https://github.com': terminal prompts disabled", .authenticationFailed),
        ("git@github.com: Permission denied (publickey).", .authenticationFailed),
        ("fatal: unable to access 'https://x/': Could not resolve host: x", .networkUnavailable),
        (" ! [rejected]        main -> main (fetch first)", .pushRejected),
        (" ! [remote rejected] main -> main (pre-receive hook declined)\nerror: failed to push some refs", .remoteRejected),
        ("remote: Repository not found.\nfatal: repository 'https://github.com/me/private.git/' not found", .authenticationFailed),
        ("CONFLICT (content): Merge conflict in a.txt\nAutomatic merge failed", .conflicts),
        ("nothing to commit, working tree clean", .nothingToCommit),
        ("error: Your local changes to the following files would be overwritten by checkout:", .localChangesWouldBeOverwritten),
        ("fatal: Unable to create '/r/.git/index.lock': File exists.", .indexLocked),
        ("error: patch failed: a.txt:1\nerror: a.txt: patch does not apply", .patchDoesNotApply),
        ("fatal: something else", .commandFailed),
    ])
    func classifies(message: String, kind: GitError.Kind) {
        let error = GitErrorClassifier.classify(arguments: ["x"], exitCode: 1, stdout: "", stderr: message)
        #expect(error.kind == kind)
        #expect(error.exitCode == 1)
        #expect(error.message == message.trimmingCharacters(in: .whitespacesAndNewlines))
    }
}
