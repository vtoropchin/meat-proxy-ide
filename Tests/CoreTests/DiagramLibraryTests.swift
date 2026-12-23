import Foundation
import Testing

@testable import Core

@MainActor
private final class FakeRenderer: DiagramRendering {
    var calls: [String] = []
    var released = 0
    var fail: [String: DiagramFailure] = [:]
    var cancel: Set<String> = []
    var bytes = 10
    var holds = false
    var waiting: [CheckedContinuation<Void, Never>] = []

    func resume() {
        holds = false
        waiting.forEach { $0.resume() }
        waiting = []
    }

    func render(_ text: String, theme: DiagramTheme) async throws -> DiagramImage {
        calls.append(text)
        if holds { await withCheckedContinuation { waiting.append($0) } }
        if cancel.contains(text) { throw CancellationError() }
        if let failure = fail[text] { throw failure }
        return DiagramImage(pdf: Data(count: bytes), width: 100, height: 50)
    }

    func releaseIfIdle() { released += 1 }
}

private let light = DiagramTheme(isDark: false, background: "#FFFFFF")
private let dark = DiagramTheme(isDark: true, background: "#1E1F22")

@MainActor
@Suite struct DiagramLibraryTests {
    private let renderer = FakeRenderer()

    @Test func onlyMermaidLanguageIsDiagram() {
        #expect(DiagramSource.isDiagram(languageHint: "mermaid"))
        #expect(DiagramSource.isDiagram(languageHint: "Mermaid"))
        #expect(DiagramSource.isDiagram(languageHint: "mermaid {init}"))
        #expect(!DiagramSource.isDiagram(languageHint: "swift"))
        #expect(!DiagramSource.isDiagram(languageHint: nil))
        #expect(!DiagramSource.isDiagram(languageHint: "mermaidx"))
    }

    @Test func sameTextAndThemeRenderedOnce() async {
        let library = DiagramLibrary(renderer: renderer)
        #expect(library.cached("a", theme: light) == nil)
        let first = await library.render("a", theme: light)
        #expect(await library.render("a", theme: light) == first)
        #expect(library.cached("a", theme: light) == first)
        _ = await library.render("a", theme: dark)
        #expect(renderer.calls == ["a", "a"])
    }

    @Test func deterministicFailuresAreCachedTransientAreNot() async {
        renderer.fail = ["bad": .syntax("line 1"), "slow": .timedOut, "none": .unavailable]
        let library = DiagramLibrary(renderer: renderer)
        for text in ["bad", "slow", "none", "bad", "slow", "none"] { _ = await library.render(text, theme: light) }
        #expect(renderer.calls == ["bad", "slow", "none", "none"])
        #expect(library.cached("bad", theme: light) == .failure(.syntax("line 1")))
    }

    @Test func tooLongTextNeverReachesRenderer() async {
        let library = DiagramLibrary(renderer: renderer)
        let text = String(repeating: "a", count: DiagramLibrary.maxTextLength + 1)
        #expect(await library.render(text, theme: light) == .failure(.textTooLong))
        #expect(library.cached(text, theme: light) == .failure(.textTooLong))
        #expect(renderer.calls.isEmpty)
    }

    @Test func cancelledRenderIsNotCached() async {
        renderer.cancel = ["a"]
        let library = DiagramLibrary(renderer: renderer)
        #expect(await library.render("a", theme: light) == nil)
        #expect(library.cached("a", theme: light) == nil)
    }

    @Test func cacheIsBoundedByCountAndBytes() async {
        let byCount = DiagramLibrary(renderer: renderer, entryLimit: 2, byteLimit: 1000)
        for text in ["a", "b", "c"] { _ = await byCount.render(text, theme: light) }
        #expect(byCount.cached("a", theme: light) == nil)
        #expect(byCount.cached("c", theme: light) != nil)

        renderer.bytes = 600
        let byBytes = DiagramLibrary(renderer: renderer, entryLimit: 10, byteLimit: 1000)
        for text in ["a", "b"] { _ = await byBytes.render(text, theme: light) }
        #expect(byBytes.cached("a", theme: light) == nil)
        #expect(byBytes.cached("b", theme: light) != nil)
    }

    /// Набор текста во время долгого рисования не копит повторов в очереди.
    @Test func waitingDuplicatesAreNotDrawnAndCancelledAreDropped() async {
        renderer.holds = true
        renderer.fail = ["slow": .timedOut]
        let library = DiagramLibrary(renderer: renderer)
        let first = Task { await library.render("slow", theme: light) }
        await Task.yield()
        let duplicate = Task { await library.render("slow", theme: light) }
        let stale = Task { await library.render("stale", theme: light) }
        await Task.yield()
        stale.cancel()
        for _ in 0..<50 { await Task.yield() }
        renderer.resume()
        #expect(await first.value == .failure(.timedOut))
        #expect(await duplicate.value == .failure(.timedOut))
        #expect(await stale.value == nil)
        #expect(renderer.calls == ["slow"])
    }

    @Test func documentLimitIsARule() {
        #expect(DiagramLibrary.rejection(slot: DiagramLibrary.maxPerDocument - 1) == nil)
        #expect(DiagramLibrary.rejection(slot: DiagramLibrary.maxPerDocument) == .tooManyDiagrams)
    }

    /// Предел mermaid считается в UTF-16.
    @Test func textLimitCountsUTF16() async {
        let library = DiagramLibrary(renderer: renderer)
        let text = String(repeating: "🏦", count: DiagramLibrary.maxTextLength / 2 + 1)
        #expect(await library.render(text, theme: light) == .failure(.textTooLong))
    }

    @Test func releaseIsForwarded() {
        DiagramLibrary(renderer: renderer).releaseIfIdle()
        #expect(renderer.released == 1)
    }
}
