import Core
import Synchronization
import Testing

/// Фейковый поиск: тест сам шлёт пачки в поток каждого запроса и видит его закрытие.
private final class FakeSearcher: TextSearching, Sendable {
    private struct State {
        var continuations: [AsyncThrowingStream<[TextSearchMatch], any Error>.Continuation] = []
        var terminated: [Bool] = []
        var queries: [TextSearchQuery] = []
    }

    private let state = Mutex(State())

    func search(_ query: TextSearchQuery) -> AsyncThrowingStream<[TextSearchMatch], any Error> {
        let (stream, continuation) = AsyncThrowingStream<[TextSearchMatch], any Error>.makeStream()
        let index = state.withLock { state in
            state.queries.append(query)
            state.continuations.append(continuation)
            state.terminated.append(false)
            return state.continuations.count - 1
        }
        continuation.onTermination = { [weak self] _ in
            self?.state.withLock { $0.terminated[index] = true }
        }
        return stream
    }

    var queries: [TextSearchQuery] { state.withLock { $0.queries } }
    var requestCount: Int { state.withLock { $0.continuations.count } }
    func isTerminated(_ index: Int) -> Bool { state.withLock { $0.terminated[index] } }
    func send(_ index: Int, _ batch: [TextSearchMatch]) { _ = state.withLock { $0.continuations[index] }.yield(batch) }
    func finish(_ index: Int, throwing error: (any Error)? = nil) {
        state.withLock { $0.continuations[index] }.finish(throwing: error)
    }
}

private func match(_ path: RepoPath, _ line: Int) -> TextSearchMatch {
    TextSearchMatch(path: path, line: line, lineText: "let value = \(line)", ranges: [4..<9])
}

@MainActor
private func settle(_ condition: () -> Bool) async {
    for _ in 0..<1_000 where !condition() { await Task.yield() }
}

@MainActor
@Suite struct FindInFilesModelTests {
    @Test func streamsBatchesGroupedByFile() async {
        let searcher = FakeSearcher()
        let model = FindInFilesModel(searcher: searcher, publishInterval: .zero)
        model.query.pattern = "value"
        model.search()
        #expect(model.state == .searching)

        searcher.send(0, [match("a.swift", 1), match("a.swift", 3)])
        await settle { model.matchCount == 2 }
        #expect(model.files.map(\.path) == ["a.swift"])

        searcher.send(0, [match("a.swift", 7), match("b.swift", 2)])
        searcher.finish(0)
        await settle { model.state != .searching }
        #expect(model.state == .finished)
        #expect(model.matchCount == 4)
        #expect(model.files.map(\.path) == ["a.swift", "b.swift"])
        #expect(model.files[0].matches.map(\.line) == [1, 3, 7])
        #expect(model.resultQuery?.pattern == "value")
    }

    @Test func newQueryCancelsRunningSearchAndDropsLateBatches() async {
        let searcher = FakeSearcher()
        let model = FindInFilesModel(searcher: searcher, publishInterval: .zero)
        model.query.pattern = "old"
        model.search()
        searcher.send(0, [match("old.swift", 1)])
        await settle { model.matchCount == 1 }

        model.query.pattern = "new"
        model.search()
        #expect(model.files.isEmpty)
        await settle { searcher.isTerminated(0) }
        #expect(searcher.isTerminated(0))

        // Запоздавшая пачка старого запроса не попадает в новые результаты.
        searcher.send(0, [match("late.swift", 1)])
        searcher.send(1, [match("new.swift", 5)])
        searcher.finish(1)
        await settle { model.state == .finished }
        #expect(model.files.map(\.path) == ["new.swift"])
        #expect(searcher.queries.map(\.pattern) == ["old", "new"])
    }

    @Test func cancelStopsStreamAndKeepsResults() async {
        let searcher = FakeSearcher()
        let model = FindInFilesModel(searcher: searcher, publishInterval: .zero)
        model.query.pattern = "x"
        model.search()
        searcher.send(0, [match("a.swift", 1)])
        await settle { model.matchCount == 1 }
        model.cancel()
        #expect(model.state == .stopped)
        await settle { searcher.isTerminated(0) }
        #expect(searcher.isTerminated(0))
        #expect(model.matchCount == 1)
    }

    @Test func coalescesBatchesUntilIntervalPasses() async throws {
        let searcher = FakeSearcher()
        let model = FindInFilesModel(searcher: searcher, publishInterval: .milliseconds(200))
        model.query.pattern = "x"
        model.search()
        let start = ContinuousClock.now
        searcher.send(0, [match("a", 1)])
        await settle { model.matchCount == 1 }
        #expect(model.matchCount == 1)
        // Следующие пачки в пределах интервала копятся, затем выходят разом.
        searcher.send(0, [match("a", 2)])
        searcher.send(0, [match("b", 1)])
        for _ in 0..<50 { await Task.yield() }
        // На нагруженном раннере yield-ы длятся дольше интервала: тогда проверять нечего.
        let count = model.matchCount
        if ContinuousClock.now - start < .milliseconds(200) { #expect(count == 1) }
        let deadline = ContinuousClock.now + .seconds(15)
        while model.matchCount != 3, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(model.matchCount == 3)
        // Конец потока выдаёт остаток сразу.
        searcher.send(0, [match("c", 1)])
        searcher.finish(0)
        await settle { model.state == .finished }
        #expect(model.matchCount == 4)
    }

    @Test func multiLineQueryIsRejected() {
        let searcher = FakeSearcher()
        let model = FindInFilesModel(searcher: searcher, publishInterval: .zero)
        model.query.pattern = "a\nb"
        model.search()
        #expect(model.state == .failed("Multi-line search is not supported"))
        #expect(searcher.requestCount == 0)
    }

    @Test func emptyQueryClearsWithoutSearching() {
        let searcher = FakeSearcher()
        let model = FindInFilesModel(searcher: searcher, publishInterval: .zero)
        model.search()
        #expect(model.state == .idle)
        #expect(searcher.requestCount == 0)
        #expect(model.resultQuery == nil)
    }

    @Test func searchIfChangedSkipsSameQuery() {
        let searcher = FakeSearcher()
        let model = FindInFilesModel(searcher: searcher, publishInterval: .zero)
        model.searchIfChanged()
        #expect(searcher.requestCount == 0)
        model.query.pattern = "a"
        model.search()
        model.searchIfChanged()
        #expect(searcher.requestCount == 1)
        model.query.isWholeWord = true
        model.searchIfChanged()
        #expect(searcher.requestCount == 2)
        model.query.pattern = ""
        model.searchIfChanged()
        #expect(model.state == .idle)
        #expect(model.files.isEmpty)
        #expect(searcher.requestCount == 2)
    }

    @Test func stopsAtMatchLimit() async {
        let searcher = FakeSearcher()
        let model = FindInFilesModel(searcher: searcher, matchLimit: 3, publishInterval: .zero)
        model.query.pattern = "x"
        model.search()
        searcher.send(0, [match("a", 1), match("a", 2), match("b", 1), match("b", 2)])
        await settle { model.state != .searching }
        #expect(model.matchCount == 3)
        #expect(model.isTruncated)
        #expect(model.state == .finished)
        await settle { searcher.isTerminated(0) }
        #expect(searcher.isTerminated(0))
    }

    @Test func errorKeepsFoundMatches() async {
        let searcher = FakeSearcher()
        let model = FindInFilesModel(searcher: searcher, publishInterval: .zero)
        model.query.pattern = "("
        model.search()
        searcher.send(0, [match("a", 1)])
        searcher.finish(0, throwing: TextSearchError(message: "unbalanced ("))
        await settle { model.state != .searching }
        #expect(model.state == .failed("unbalanced ("))
        #expect(model.matchCount == 1)
    }
}

@Suite struct FileMaskTests {
    @Test func parsesIncludesAndExcludes() {
        let mask = FileMask(" *.swift, !*Tests*.swift ,, Sources/**/*.md, ./Package.swift ")
        #expect(mask.patterns == [
            .init("*.swift"), .init("*Tests*.swift", isExcluded: true), .init("Sources/**/*.md"),
            .init("Package.swift"),
        ])
        #expect(mask.patterns.map(\.isPathPattern) == [false, false, true, false])
        #expect(FileMask("  , ! ,").isEmpty)
    }
}

@Suite struct TextSearchMatchTests {
    @Test func trimsIndentAndKeepsRanges() {
        let match = TextSearchMatch(path: "a", line: 3, lineText: "    let foo = foo + 1\r", ranges: [8..<11, 14..<17])
        #expect(match.preview == "let foo = foo + 1")
        #expect(match.previewRanges == [4..<7, 10..<13])
        #expect(match.column == 9)
        #expect(match.position == TextPosition(line: 3, column: 9))
    }

    @Test func clipsLongLineAroundFirstMatch() {
        let line = String(repeating: "a", count: 1_000) + "NEEDLE" + String(repeating: "b", count: 1_000)
        let match = TextSearchMatch(path: "min.js", line: 1, lineText: line, ranges: [1_000..<1_006])
        #expect(match.preview.hasPrefix("…"))
        #expect(match.preview.hasSuffix("…"))
        #expect(match.preview.utf16.count == TextSearchMatch.previewLimit + 2)
        let range = match.previewRanges[0]
        let units = Array(match.preview.utf16)[range]
        #expect(String(decoding: units, as: UTF16.self) == "NEEDLE")
        #expect(match.column == 1_001)
    }

    @Test func dropsEmptyAndOutOfBoundsRangesAndCountsUTF16() {
        let match = TextSearchMatch(path: "a", line: 1, lineText: "😀 x", ranges: [3..<4, 5..<5, 9..<12])
        #expect(match.preview == "😀 x")
        #expect(match.previewRanges == [3..<4])
        #expect(match.column == 4)
    }

    @Test func matchInsideIndentIsShown() {
        let match = TextSearchMatch(path: "a", line: 1, lineText: "  x", ranges: [0..<2])
        #expect(match.preview == "  x")
        #expect(match.previewRanges == [0..<2])
    }
}
