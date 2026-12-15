import Core
import Foundation
import Testing
@testable import Git

/// Действия лога (cherry-pick, revert) и чтение большой истории настоящим git.
@Suite struct GitLogIntegrationTests {
    @Test func cherryPickAndRevertApplyCommitToCurrentBranch() async throws {
        let repo = try TestRepository()
        try repo.write("a.txt", "base\n")
        try repo.commitAll("base")
        try repo.git(["switch", "-q", "-c", "feature"])
        try repo.write("b.txt", "feature\n")
        try repo.commitAll("add b")
        let feature = ObjectID(try repo.head())
        try repo.git(["switch", "-q", "main"])

        try await repo.client.cherryPick(feature, mainline: nil)
        #expect(try repo.read("b.txt") == "feature\n")
        #expect(try repo.git(["log", "-1", "--format=%s"]) == "add b\n")

        let picked = ObjectID(try repo.head())
        try await repo.client.revert(picked, mainline: nil)
        #expect(!FileManager.default.fileExists(atPath: repo.url.appendingPathComponent("b.txt").path))
        #expect(try repo.git(["log", "-1", "--format=%s"]).hasPrefix("Revert \"add b\""))
        #expect(try await repo.client.inProgressOperation() == .none)
    }

    /// Многострочный первый абзац: git `%s` склеивает его строки, в колонку Subject идёт только
    /// первая физическая строка, полное сообщение сохраняет переводы строк.
    @Test func multilineFirstParagraphKeepsFirstLineAndFullMessage() async throws {
        let repo = try TestRepository()
        try repo.write("a.txt", "base\n")
        try repo.commitAll("fix: first line\nsecond line\n\nBody line 1\nBody line 2")
        try repo.write("a.txt", "next\n")
        try repo.commitAll("plain subject\n\nplain body")

        let commits = try await repo.client.log(LogQuery())
        #expect(commits.map(\.subject) == ["plain subject", "fix: first line second line"], "семантика %s прежняя")
        #expect(commits[1].summaryLine == "fix: first line")
        #expect(commits[1].fullMessage == "fix: first line\nsecond line\n\nBody line 1\nBody line 2")
        #expect(commits[1].body == "Body line 1\nBody line 2")
        #expect(commits[0].subjectParagraph == nil)
        #expect(commits[0].summaryLine == "plain subject")
        #expect(commits[0].fullMessage == "plain subject\n\nplain body")
    }

    @Test func mergeCommitIsRevertedAgainstFirstParent() async throws {
        let repo = try TestRepository()
        try repo.write("a.txt", "base\n")
        try repo.commitAll("base")
        try repo.git(["switch", "-q", "-c", "feature"])
        try repo.write("f.txt", "f\n")
        try repo.commitAll("feature")
        try repo.git(["switch", "-q", "main"])
        try repo.write("m.txt", "m\n")
        try repo.commitAll("main")
        try repo.git(["merge", "-q", "--no-ff", "--no-edit", "feature"])
        let merge = ObjectID(try repo.head())

        // Без mainline git отказывается; модель лога передаёт 1 для merge-коммитов.
        await #expect(throws: GitError.self) { try await repo.client.revert(merge, mainline: nil) }
        try await repo.client.revert(merge, mainline: 1)
        #expect(!FileManager.default.fileExists(atPath: repo.url.appendingPathComponent("f.txt").path))
        #expect(try repo.read("m.txt") == "m\n")
    }

    @Test func cherryPickConflictLeavesOperationInProgress() async throws {
        let repo = try TestRepository()
        try repo.write("a.txt", "base\n")
        try repo.commitAll("base")
        try repo.git(["switch", "-q", "-c", "feature"])
        try repo.write("a.txt", "feature\n")
        try repo.commitAll("feature")
        let feature = ObjectID(try repo.head())
        try repo.git(["switch", "-q", "main"])
        try repo.write("a.txt", "main\n")
        try repo.commitAll("main")

        await #expect {
            try await repo.client.cherryPick(feature, mainline: nil)
        } throws: { ($0 as? GitError)?.kind == .conflicts }
        #expect(try await repo.client.inProgressOperation() == .cherryPick)
        try await repo.client.control(.cherryPick, .abort)
        #expect(try await repo.client.inProgressOperation() == .none)
    }

    @Test func revisionLooksLikeOptionIsNotParsedAsOne() async throws {
        let repo = try TestRepository()
        try repo.write("a.txt", "base\n")
        try repo.commitAll("base")
        await #expect(throws: GitError.self) { try await repo.client.cherryPick(ObjectID("--abort"), mainline: nil) }
        #expect(try await repo.client.inProgressOperation() == .none)
    }

    /// Приёмка: 50 000 коммитов со слияниями читаются и раскладываются в граф за секунды,
    /// граф корректен для merge-коммитов (каждая линия к родителю непрерывна).
    @Test func fiftyThousandCommitsLoadAndLayOutQuickly() async throws {
        let repo = try TestRepository()
        let count = 50_000
        try FastImport.history(count: count, mergeEvery: 7, into: repo)

        let clock = ContinuousClock()
        var commits: [Commit] = []
        let readTime = try await clock.measure {
            commits = try await repo.client.log(LogQuery(revisions: .all, maxCount: GitLogModel.commitLimit + 1))
        }
        var graph = CommitGraph(rows: [])
        let layoutTime = clock.measure { graph = CommitGraph.layout(commits) }
        print("log 50k: read \(readTime), layout \(layoutTime), lanes \(graph.maxWidth)")

        #expect(commits.count == count)
        #expect(commits.filter(\.isMerge).count > count / 10)
        #expect(graph.rows.count == count)
        // Раскладка — наш алгоритм: порог с запасом ×10 к замеру на раннере CI (~0,4 с).
        // Чтение — время git под нагрузкой параллельных тестов (7–17 с в CI): порог только
        // против зависания или квадратичного разбора.
        #expect(layoutTime < .seconds(5), "раскладка 50k коммитов")
        #expect(readTime < .seconds(90), "чтение 50k коммитов")

        // Непрерывность линий: что уходит вниз из строки, приходит сверху в следующую.
        for i in 0..<(graph.rows.count - 1) {
            let down = Set(graph.rows[i].edges.filter { $0.half == .lower }.map(\.to))
            let up = Set(graph.rows[i + 1].edges.filter { $0.half == .upper }.map(\.from))
            guard down == up else {
                Issue.record("разрыв линий между строками \(i) и \(i + 1)")
                break
            }
        }
    }
}

/// Быстрая генерация истории через `git fast-import`: линейная main и короткие ветки,
/// сливаемые обратно merge-коммитами.
enum FastImport {
    static func history(count: Int, mergeEvery: Int, into repo: TestRepository) throws {
        var stream = ""
        stream.reserveCapacity(count * 160)
        var mark = 0
        var mainTip = 0
        var featureTip = 0
        var time = 1_600_000_000
        func commit(ref: String, parents: [Int], message: String) -> Int {
            mark += 1
            time += 60
            stream += "commit \(ref)\nmark :\(mark)\n"
            stream += "author Dev <dev@example.com> \(time) +0000\ncommitter Dev <dev@example.com> \(time) +0000\n"
            stream += "data \(message.utf8.count)\n\(message)\n"
            if let first = parents.first { stream += "from :\(first)\n" }
            for parent in parents.dropFirst() { stream += "merge :\(parent)\n" }
            stream += "M 644 inline f\(mark % 50).txt\ndata 2\n\(mark % 10)\n\n"
            return mark
        }
        var made = 0
        mainTip = commit(ref: "refs/heads/main", parents: [], message: "root")
        made += 1
        featureTip = mainTip
        while made < count {
            if made % mergeEvery == 0, featureTip != mainTip {
                mainTip = commit(ref: "refs/heads/main", parents: [mainTip, featureTip], message: "merge \(made)")
                featureTip = mainTip
            } else if made % 2 == 0 {
                featureTip = commit(ref: "refs/heads/feature", parents: [featureTip], message: "feature \(made)")
            } else {
                mainTip = commit(ref: "refs/heads/main", parents: [mainTip], message: "main \(made)")
            }
            made += 1
        }
        let input = repo.url.deletingLastPathComponent().appendingPathComponent("import.stream")
        try stream.write(to: input, atomically: true, encoding: .utf8)
        try repo.git(["fast-import", "--quiet", "--force"], stdinFile: input)
        try repo.git(["reset", "-q", "--hard", "main"])
    }
}
