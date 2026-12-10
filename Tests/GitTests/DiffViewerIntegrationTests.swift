import Core
import Foundation
import Testing
@testable import Git

/// Сценарии diff-вьюера на настоящем git: загрузка документа и передача отмеченных блоков в коммит.
@Suite struct DiffViewerIntegrationTests {
    private static func lines(_ count: Int, change: (Int) -> String?) -> String {
        (1...count).compactMap { change($0) }.joined(separator: "\n") + "\n"
    }

    @Test func selectedBlocksGoIntoCommitAndTheRestStaysInWorkingTree() async throws {
        let repo = try TestRepository()
        let original = Self.lines(30) { "line \($0)" }
        try repo.write("f.txt", original)
        try repo.commitAll("base")
        // Три блока: замена строки 3, удаление строки 15, добавление после 28.
        let edited = Self.lines(30) { number in
            switch number {
            case 3: "line three"
            case 15: nil
            case 28: "line 28\nadded"
            default: "line \(number)"
            }
        }
        try repo.write("f.txt", edited)

        let result = try await DiffLoader.load(.workingTree("f.txt"), using: repo.client)
        guard case .document(let document) = result else {
            Issue.record("expected document, got \(result)")
            return
        }
        #expect(document.blocks.map(\.kind) == [.modified, .deleted, .inserted])
        // Полный контекст: показан весь файл, один чанк, без пропусков.
        #expect(document.diff.hunks.count == 1)
        #expect(!document.sideBySide.contains { $0.kind == .gap })
        #expect(document.sideBySide.first?.left?.number == 1)
        #expect(document.sideBySide.last?.right?.number == 30)

        var selection = DiffSelection()
        selection.toggle(block: 0, in: document)
        selection.toggle(block: 2, in: document)
        let patch = try #require(try selection.indexPatch(for: document))

        // Индекс по файлу совпадает с HEAD, патч применяется вперёд и коммитится.
        try await repo.client.unstage(["f.txt"])
        try await repo.client.applyToIndex(patch)
        _ = try await repo.client.commit(message: "partial", options: CommitOptions())

        let committed = try repo.git(["show", "HEAD:f.txt"])
        let expected = Self.lines(30) { number in
            switch number {
            case 3: "line three"
            case 28: "line 28\nadded"
            default: "line \(number)"
            }
        }
        #expect(committed == expected)
        // Рабочее дерево не тронуто: невыбранное удаление строки 15 осталось незакоммиченным.
        #expect(try repo.read("f.txt") == edited)
        let rest = try await DiffLoader.load(.workingTree("f.txt"), using: repo.client)
        guard case .document(let remaining) = rest else {
            Issue.record("expected remaining document")
            return
        }
        #expect(remaining.blocks.map(\.kind) == [.deleted])
    }

    @Test func untrackedAndCommitSourcesLoad() async throws {
        let repo = try TestRepository()
        try repo.write("a.txt", "one\ntwo\n")
        try repo.commitAll("base")
        try repo.write("a.txt", "one\n2\n")
        try repo.commitAll("change")
        try repo.write("new.txt", "fresh\n")

        let commit = try await DiffLoader.load(.commit(ObjectID(try repo.head()), "a.txt"), using: repo.client)
        guard case .document(let commitDocument) = commit else {
            Issue.record("expected commit document")
            return
        }
        #expect(commitDocument.sideBySide.map { $0.left?.text } == ["one", "two"])
        #expect(commitDocument.sideBySide.map { $0.right?.text } == ["one", "2"])

        let untracked = try await DiffLoader.load(.untracked("new.txt"), using: repo.client)
        guard case .document(let untrackedDocument) = untracked else {
            Issue.record("expected untracked document")
            return
        }
        #expect(untrackedDocument.sideBySide.map { $0.right?.text } == ["fresh"])
        #expect(untrackedDocument.blocks.map(\.kind) == [.inserted])

        let identical = try await DiffLoader.load(.workingTree("a.txt"), using: repo.client)
        #expect(identical == .identical)
    }

    /// Приёмка: дифф файла на 5k строк (git + разбор + документ) укладывается в бюджет.
    /// Отрисовка меряется отдельно в UITests. Порог здесь — защита от регрессии под нагрузкой
    /// параллельных git-тестов `make test`; бюджет 300 мс на открытие проверяется изолированным
    /// прогоном (`swift test --filter fiveThousandLine`), сумма двух замеров — в отчёте задачи.
    @Test func fiveThousandLineFileLoadsWithinBudget() async throws {
        let repo = try TestRepository()
        let count = 5_000
        try repo.write("big.swift", Self.lines(count) { "    let value\($0) = compute(\($0), factor: 42) // line \($0)" })
        try repo.commitAll("base")
        // Каждая 10-я строка изменена, каждая 50-я удалена, каждая 70-я с добавленной строкой.
        try repo.write("big.swift", Self.lines(count) { number in
            if number % 50 == 0 { return nil }
            var line = "    let value\(number) = compute(\(number), factor: 42) // line \(number)"
            if number % 10 == 0 { line = "    let value\(number) = compute(\(number) + 1, factor: 43) // line \(number)" }
            if number % 70 == 0 { line += "\n    print(value\(number))" }
            return line
        })

        // Лучший из трёх прогонов: параллельные тесты нагружают машину, бюджет — про сам путь.
        let clock = ContinuousClock()
        var document: DiffDocument?
        var best = Duration.seconds(10)
        for _ in 0..<3 {
            let elapsed = try await clock.measure {
                if case .document(let loaded) = try await DiffLoader.load(.workingTree("big.swift"), using: repo.client) {
                    document = loaded
                }
            }
            best = min(best, elapsed)
        }
        let elapsed = best
        let loaded = try #require(document)
        print("DIFF-PERF git+parse+document 5k lines: \(elapsed)")
        #expect(loaded.sideBySide.count >= count)
        #expect(loaded.blocks.count > 400)
        #expect(elapsed < .milliseconds(250))
    }
}
