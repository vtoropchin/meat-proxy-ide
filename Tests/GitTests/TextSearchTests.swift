import Core
import Foundation
import Testing
@testable import Git

private func collect(_ stream: AsyncThrowingStream<[TextSearchMatch], any Error>) async throws -> [TextSearchMatch] {
    var all: [TextSearchMatch] = []
    for try await batch in stream { all += batch }
    return all
}

/// Репозиторий для поиска: отслеживаемые, неотслеживаемые, игнорируемые и бинарные файлы.
private func searchRepository() throws -> TestRepository {
    let repo = try TestRepository()
    try repo.write(".gitignore", "build/\n")
    try repo.write("Sources/App.swift", "struct App {\n    let title = \"Hello\"\n    func hello() { print(title) }\n}\n")
    try repo.write("Sources/Model.swift", "let helloWorld = 1\nlet HELLO = 2\n")
    try repo.write("README.md", "Say hello to the app.\n")
    try repo.commitAll("initial")
    try repo.write("Notes/todo.txt", "hello from untracked\n")
    try repo.write("build/out.txt", "hello ignored\n")
    try Data([0x68, 0x65, 0x6C, 0x6C, 0x6F, 0x00, 0x01]).write(to: repo.url.appendingPathComponent("blob.bin"))
    return repo
}

@Suite struct GitGrepSearcherTests {
    @Test func findsInTrackedAndUntrackedSkippingIgnoredAndBinary() async throws {
        let repo = try searchRepository()
        let searcher = GitGrepSearcher(root: repo.root, environment: repo.environment)
        let matches = try await collect(searcher.search(TextSearchQuery(pattern: "hello")))
        let paths = Set(matches.map(\.path.rawValue))
        #expect(paths == ["Sources/App.swift", "Sources/Model.swift", "README.md", "Notes/todo.txt"])

        let app = try #require(matches.first { $0.path == "Sources/App.swift" && $0.line == 2 })
        #expect(app.preview == "let title = \"Hello\"")
        #expect(app.previewRanges == [13..<18])
        #expect(app.position == TextPosition(line: 2, column: 18))

        let model = matches.filter { $0.path == "Sources/Model.swift" }
        #expect(model.map(\.line) == [1, 2])
    }

    @Test func caseSensitiveWholeWordAndRegex() async throws {
        let repo = try searchRepository()
        let searcher = GitGrepSearcher(root: repo.root, environment: repo.environment)

        let sensitive = try await collect(searcher.search(TextSearchQuery(pattern: "HELLO", isCaseSensitive: true)))
        #expect(sensitive.map(\.path) == ["Sources/Model.swift"])

        let word = try await collect(searcher.search(TextSearchQuery(pattern: "hello", isWholeWord: true)))
        #expect(!word.contains { $0.preview.contains("helloWorld") })
        #expect(word.contains { $0.path == "README.md" })

        let regex = try await collect(
            searcher.search(TextSearchQuery(pattern: #"let\s+\w+\s*=\s*\d"#, isCaseSensitive: true, isRegex: true)))
        #expect(regex.map(\.line) == [1, 2])
        #expect(regex.first?.previewRanges == [0..<18])
    }

    @Test func fileMaskIncludesAndExcludes() async throws {
        let repo = try searchRepository()
        let searcher = GitGrepSearcher(root: repo.root, environment: repo.environment)

        let swift = try await collect(searcher.search(TextSearchQuery(pattern: "hello", fileMask: FileMask("*.swift"))))
        #expect(Set(swift.map(\.path.rawValue)) == ["Sources/App.swift", "Sources/Model.swift"])

        let notSwift = try await collect(
            searcher.search(TextSearchQuery(pattern: "hello", fileMask: FileMask("!*.swift"))))
        #expect(Set(notSwift.map(\.path.rawValue)) == ["README.md", "Notes/todo.txt"])

        // Имя каталога в маске — каталог со всем содержимым, как у rg.
        let directory = try await collect(searcher.search(TextSearchQuery(pattern: "hello", fileMask: FileMask("Notes"))))
        #expect(directory.map(\.path.rawValue) == ["Notes/todo.txt"])
        let withoutSources = try await collect(
            searcher.search(TextSearchQuery(pattern: "hello", fileMask: FileMask("!Sources"))))
        #expect(Set(withoutSources.map(\.path.rawValue)) == ["README.md", "Notes/todo.txt"])

        let path = try await collect(
            searcher.search(TextSearchQuery(pattern: "hello", fileMask: FileMask("Sources/*.swift, !Model.swift"))))
        #expect(Set(path.map(\.path.rawValue)) == ["Sources/App.swift"])
    }

    @Test func invalidRegexIsAnError() async throws {
        let repo = try searchRepository()
        let searcher = GitGrepSearcher(root: repo.root, environment: repo.environment)
        await #expect(throws: TextSearchError.self) {
            _ = try await collect(searcher.search(TextSearchQuery(pattern: "(", isRegex: true)))
        }
    }

    @Test func caseInsensitiveLiteralWithNonASCIIAndSpecials() async throws {
        let repo = try TestRepository()
        try repo.write("ru.txt", "Скажи ПРИВЕТ миру\nfoo(1) + [x]\n")
        try repo.commitAll("ru")
        let searcher = GitGrepSearcher(root: repo.root, environment: repo.environment)
        let russian = try await collect(searcher.search(TextSearchQuery(pattern: "привет")))
        #expect(russian.map(\.line) == [1])
        #expect(russian.first?.previewRanges == [6..<12])
        let specials = try await collect(searcher.search(TextSearchQuery(pattern: "FOO(1) + [X]")))
        #expect(specials.map(\.line) == [2])
    }

    @Test func noMatchesIsEmptyNotError() async throws {
        let repo = try searchRepository()
        let searcher = GitGrepSearcher(root: repo.root, environment: repo.environment)
        let matches = try await collect(searcher.search(TextSearchQuery(pattern: "zzz-not-there")))
        #expect(matches.isEmpty)
    }

    /// Остановка чтения на первой пачке огромного вывода завершает поиск сразу, не дожидаясь
    /// конца git grep: первая пачка — лишь часть совпадений, процесс git после остановки снят.
    @Test func stoppingEarlyEndsLongSearch() async throws {
        let repo = try TestRepository()
        // Метка в каждой строке и в образце: по ней pgrep находит именно этот git grep.
        // Образец простой строкой — регулярное выражение (PCRE) на плотных совпадениях медленное.
        let token = "zq\(Int.random(in: 100_000...999_999))"
        let line = "needle\(token) needle needle needle needle needle needle needle\n"
        let lineCount = 400_000
        try repo.write("big.txt", String(repeating: line, count: lineCount))
        try repo.commitAll("big")
        let searcher = GitGrepSearcher(root: repo.root, environment: repo.environment)
        var batches = 0
        for try await batch in searcher.search(TextSearchQuery(pattern: "needle\(token)")) {
            #expect(!batch.isEmpty)
            #expect(batch.count < lineCount, "совпадения приходят пачками по мере вывода git")
            batches += 1
            break
        }
        #expect(batches == 1)
        // Ждём снятия git без порога скорости: на занятом раннере это может занять секунды.
        var alive = true
        for _ in 0..<300 where alive {
            try await Task.sleep(for: .milliseconds(100))
            alive = isRunning(token)
        }
        #expect(!alive, "git grep снят после остановки чтения")
    }

    /// Отмена медленного поиска (PCRE на плотных совпадениях) останавливает процесс git.
    @Test func cancellationKillsRunningProcess() async throws {
        let repo = try TestRepository()
        try repo.write("big.txt", String(repeating: "needle needle needle needle\n", count: 300_000))
        try repo.commitAll("big")
        let searcher = GitGrepSearcher(root: repo.root, environment: repo.environment)
        let token = "zq\(Int.random(in: 100_000...999_999))"
        let consumer = Task {
            for try await _ in searcher.search(TextSearchQuery(pattern: "needle|\(token)", isCaseSensitive: true, isRegex: true)) {}
        }
        try await Task.sleep(for: .milliseconds(500))
        #expect(isRunning(token))
        consumer.cancel()
        _ = await consumer.result
        var alive = true
        for _ in 0..<50 where alive {
            try await Task.sleep(for: .milliseconds(100))
            alive = isRunning(token)
        }
        #expect(!alive)
    }
}

private func isRunning(_ token: String) -> Bool {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
    process.arguments = ["-f", token]
    process.standardOutput = FileHandle.nullDevice
    try? process.run()
    process.waitUntilExit()
    return process.terminationStatus == 0
}

@Suite struct TextSearchArgumentTests {
    @Test func gitGrepArguments() {
        let query = TextSearchQuery(
            pattern: "-x", isCaseSensitive: false, isWholeWord: true, isRegex: true,
            fileMask: FileMask("*.swift, !/Tests/**"))
        let arguments = GitGrepArguments.make(query, dialect: .perl)
        #expect(arguments.contains("-i"))
        #expect(arguments.contains("-w"))
        #expect(arguments.contains("-P"))
        #expect(Array(arguments.suffix(5)) == [
            "-x", "--", ":(glob)**/*.swift", ":(glob)**/*.swift/**", ":(glob,exclude)Tests/**",
        ])
        #expect(arguments[arguments.count - 6] == "-e")
        #expect(GitGrepArguments.make(TextSearchQuery(pattern: "a", isCaseSensitive: true), dialect: .perl)
            .contains("-F"))
        #expect(GitGrepArguments.make(TextSearchQuery(pattern: "a", isRegex: true), dialect: .extended).contains("-E"))
        // Без учёта регистра буквальный текст раскрывается в выражение, `-i` не передаётся.
        let folded = GitGrepArguments.make(TextSearchQuery(pattern: "a.Ж"), dialect: .perl)
        #expect(!folded.contains("-i"))
        #expect(folded.contains("-E"))
        #expect(folded.contains(#"[aA]\.(ж|Ж)"#))
        #expect(GitGrepArguments.caseFoldedLiteral("Ж", dialect: .perl) == "(?:ж|Ж)")
        #expect(GitGrepArguments.caseFoldedLiteral("ß(1)", dialect: .extended) == #"ß\(1\)"#)
        #expect(GitGrepArguments.caseFoldedLiteral("Ж", dialect: .extended) == "(ж|Ж)")
    }

    @Test func ripgrepArguments() {
        let query = TextSearchQuery(pattern: "a.b", isCaseSensitive: true, fileMask: FileMask("!*.md, Sources/**"))
        let arguments = RipgrepArguments.make(query)
        #expect(arguments.contains("--case-sensitive"))
        #expect(arguments.contains("--fixed-strings"))
        let globs = arguments.enumerated().filter { $0.offset > 0 && arguments[$0.offset - 1] == "--glob" }.map(\.element)
        #expect(globs == ["/Sources/**", "!*.md", "!.git"])
        #expect(Array(arguments.suffix(4)) == ["-e", "a.b", "--", "."])
    }
}

@Suite struct TextSearchOutputTests {
    @Test func parsesRipgrepJSONMatch() throws {
        let json = #"{"type":"match","data":{"path":{"text":"./Sources/é.swift"},"lines":{"text":"  é = foo(foo)\n"},"line_number":7,"absolute_offset":10,"submatches":[{"match":{"text":"foo"},"start":7,"end":10},{"match":{"text":"foo"},"start":11,"end":14}]}}"#
        let match = try #require(RipgrepOutput.match(Array(json.utf8)))
        #expect(match.path == "Sources/é.swift")
        #expect(match.line == 7)
        #expect(match.preview == "é = foo(foo)")
        // Байты 7..10 при двухбайтовом «é» — UTF-16 6..9.
        #expect(match.column == 7)
        #expect(match.previewRanges == [4..<7, 8..<11])
        #expect(RipgrepOutput.match(Array(#"{"type":"begin","data":{}}"#.utf8)) == nil)
    }

    @Test func parsesGitGrepLineWithFallbackColumn() throws {
        let line = Array("a/b.txt".utf8) + [0] + Array("3".utf8) + [0] + Array("4".utf8) + [0] + Array("é xyz".utf8)
        // Выражение без совпадения в ICU — отметка по колонке git.
        let highlighter = MatchHighlighter(TextSearchQuery(pattern: "[[:alpha:]]{99}", isRegex: true))
        let match = try #require(GitGrepOutput.match(line, highlighter: highlighter))
        #expect(match.path == "a/b.txt")
        #expect(match.line == 3)
        #expect(match.column == 3)
        #expect(match.previewRanges == [2..<3])
    }

    @Test func utf16OffsetsInOnePass() {
        let bytes = Array("aé😀b".utf8)  // 1 + 2 + 4 + 1 байт
        #expect(UTF16Offsets.convert(byteOffsets: [7, 0, 3, 1], in: bytes) == [4, 0, 2, 1])
        #expect(UTF16Offsets.convert(byteOffsets: [99], in: bytes) == [5])
    }

    @Test func errorMessageDropsPrefixes() {
        #expect(GitGrepOutput.errorMessage(Array("fatal: bad regex\n\n".utf8)) == "bad regex")
        #expect(GitGrepOutput.lacksPCRE("cannot use Perl-compatible regexes when not compiled with USE_LIBPCRE"))
    }
}

/// Ripgrep проверяется, только если установлен (в CI и на машине без rg — пропуск).
@Suite struct RipgrepSearcherTests {
    static let executable = RipgrepLocator.find(inPath: ProcessInfo.processInfo.environment["PATH"] ?? "")

    @Test(.enabled(if: executable != nil)) func findsLikeGitGrep() async throws {
        let repo = try searchRepository()
        let searcher = RipgrepSearcher(root: repo.root, executableURL: try #require(Self.executable), environment: repo.environment)
        let matches = try await collect(searcher.search(TextSearchQuery(pattern: "hello")))
        #expect(Set(matches.map(\.path.rawValue)) == ["Sources/App.swift", "Sources/Model.swift", "README.md", "Notes/todo.txt"])
        let swift = try await collect(searcher.search(TextSearchQuery(pattern: "hello", fileMask: FileMask("*.swift"))))
        #expect(Set(swift.map(\.path.rawValue)) == ["Sources/App.swift", "Sources/Model.swift"])
    }
}
