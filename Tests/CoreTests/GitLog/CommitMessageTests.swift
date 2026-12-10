import Core
import Testing

@Suite struct CommitMessageTests {
    @Test func firstLineOfMultilineMessage() {
        #expect(CommitMessage.firstLine(of: "fix: wrap\nsecond line\n\nbody") == "fix: wrap")
        #expect(CommitMessage.firstLine(of: "crlf subject\r\nnext") == "crlf subject")
        #expect(CommitMessage.firstLine(of: "cr subject\rnext") == "cr subject")
    }

    @Test func firstLineSkipsBlankLinesAndTrims() {
        #expect(CommitMessage.firstLine(of: "\n  \n\t padded \t\nrest") == "padded")
        #expect(CommitMessage.firstLine(of: "single") == "single")
        #expect(CommitMessage.firstLine(of: "") == "")
        #expect(CommitMessage.firstLine(of: " \n\n ") == "")
    }

    @Test func commitSummaryAndFullMessage() {
        let signature = Signature(name: "Dev", email: "dev@example.com", timestamp: 0)
        let commit = Commit(
            id: ObjectID("a"), parents: [], author: signature, committer: signature,
            subject: "feat: title continued", body: "line 1\nline 2", subjectParagraph: "feat: title\ncontinued")
        #expect(commit.summaryLine == "feat: title")
        #expect(commit.fullMessage == "feat: title\ncontinued\n\nline 1\nline 2")
        let bare = Commit(id: ObjectID("b"), parents: [], author: signature, committer: signature, subject: "only")
        #expect(bare.fullMessage == "only")
    }
}
