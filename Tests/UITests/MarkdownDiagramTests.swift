import AppKit
import Core
import Testing

@testable import UI

/// Рисует «схему» размером из текста; умеет ждать разрешения.
@MainActor
private final class FakeDiagramRenderer: DiagramRendering {
    var calls: [(text: String, theme: DiagramTheme)] = []
    var released = 0
    var fail: [String: DiagramFailure] = [:]
    var holds = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    var texts: [String] { calls.map(\.text) }

    func render(_ text: String, theme: DiagramTheme) async throws -> DiagramImage {
        calls.append((text, theme))
        if holds { await withCheckedContinuation { waiting.append($0) } }
        if let failure = fail[text] { throw failure }
        return DiagramImage(pdf: Self.pdf(width: 200, height: 300), width: 200, height: 300)
    }

    func releaseIfIdle() { released += 1 }

    func resume() {
        holds = false
        waiting.forEach { $0.resume() }
        waiting = []
    }

    static func pdf(width: CGFloat, height: CGFloat) -> Data {
        // Не `dataWithPDF` вью: печать оставляет светлый внешний вид другим тестам.
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: width, height: height)
        guard let consumer = CGDataConsumer(data: data), let context = CGContext(consumer: consumer, mediaBox: &box, nil)
        else { return Data() }
        context.beginPDFPage(nil)
        context.endPDFPage()
        context.closePDF()
        return data as Data
    }
}

@MainActor
@Suite struct MarkdownDiagramTests {
    private let renderer = FakeDiagramRenderer()
    private let preview: MarkdownPreviewView
    private let window: NSWindow

    init() {
        preview = MarkdownPreviewView(path: RepoPath("doc.md"), diagrams: DiagramLibrary(renderer: renderer))
        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 600, height: 400), styleMask: [.titled], backing: .buffered,
            defer: true)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .aqua)
        window.contentView = preview
        preview.layoutSubtreeIfNeeded()
    }

    private var text: String { preview.textView.string }

    private var cells: [DiagramAttachmentCell] {
        var cells: [DiagramAttachmentCell] = []
        let storage = preview.textView.textStorage!
        storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length)) { value, _, _ in
            if let cell = (value as? NSTextAttachment)?.attachmentCell as? DiagramAttachmentCell { cells.append(cell) }
        }
        return cells
    }

    private func fence(_ source: String, language: String = "mermaid", mark: String = "```") -> String {
        "\(mark)\(language)\n\(source)\n\(mark)\n"
    }

    @Test func mermaidBlocksBecomePicturesOtherCodeStays() async {
        await preview.show(fence("graph A") + "\n" + fence("let a = 1", language: "swift"))
        #expect(renderer.texts == ["graph A"])
        #expect(cells.count == 1)
        #expect(!text.contains("graph A"))
        #expect(text.contains("let a = 1"))
    }

    @Test func tildeFencesListsQuotesAndAnyCaseAreDiagrams() async {
        await preview.show(
            fence("one", language: "Mermaid", mark: "~~~") + "\n- item\n\n  ```mermaid\n  two\n  ```\n\n> ```MERMAID\n> three\n> ```\n")
        #expect(renderer.texts == ["one", "two", "three"])
        #expect(cells.count == 3)
    }

    @Test func withoutRendererBlockStaysCode() async {
        let plain = MarkdownPreviewView(path: RepoPath("doc.md"))
        await plain.show(fence("graph A"))
        #expect(plain.textView.string.contains("graph A"))
    }

    @Test func failureShowsCodeAndReasonAndKeepsDocument() async {
        renderer.fail = ["bad": .syntax("Parse error on line 1")]
        await preview.show("# Title\n\n" + fence("bad") + "\n" + fence("good") + "\nTail")
        #expect(text.contains("bad\n"))
        #expect(text.contains(DiagramFailure.syntax("Parse error on line 1").message))
        #expect(text.contains("Title") && text.contains("Tail"))
        #expect(cells.count == 1)
    }

    @Test func diagramsBeyondLimitStayCode() async {
        let document = (0...DiagramLibrary.maxPerDocument).map { fence("graph \($0)") }.joined(separator: "\n")
        await preview.show(document)
        #expect(renderer.calls.count == DiagramLibrary.maxPerDocument)
        #expect(cells.count == DiagramLibrary.maxPerDocument)
        #expect(text.contains(DiagramFailure.tooManyDiagrams.message))
        #expect(text.contains("graph \(DiagramLibrary.maxPerDocument)"))
    }

    @Test func onlyChangedDiagramIsRedrawnAndOldPictureStaysMeanwhile() async throws {
        await preview.show(fence("first") + "\n" + fence("second"))
        renderer.holds = true
        let update = Task { await preview.show(fence("first") + "\n" + fence("second edited")) }
        for _ in 0..<200 where renderer.calls.count < 3 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(renderer.texts == ["first", "second", "second edited"])
        // Пока новая не готова, на месте схемы прежняя картинка, а не код.
        #expect(cells.count == 2)
        #expect(!text.contains("second"))
        renderer.resume()
        await update.value
        #expect(cells.count == 2)
    }

    @Test func textAppearsBeforeDiagramIsReady() async throws {
        renderer.holds = true
        let update = Task { await preview.show("Intro\n\n" + fence("graph A")) }
        for _ in 0..<200 where renderer.calls.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        #expect(text.contains("Intro") && text.contains("graph A"))
        renderer.resume()
        await update.value
        #expect(cells.count == 1 && !text.contains("graph A"))
    }

    /// Схема выше видимой части выросла — читаемый абзац остаётся на месте.
    @Test func pictureAboveViewportDoesNotMoveVisibleText() async throws {
        let paragraphs = (0..<60).map { "Paragraph \($0)" }.joined(separator: "\n\n")
        renderer.holds = true
        let update = Task { await preview.show(fence("graph A") + "\n" + paragraphs) }
        for _ in 0..<200 where renderer.calls.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        preview.scroll(toY: 500)
        let before = try #require(offsetFromTop(of: "Paragraph 30"))
        renderer.resume()
        await update.value
        let after = try #require(offsetFromTop(of: "Paragraph 30"))
        #expect(abs(after - before) < 2)
        #expect(preview.scrollView.contentView.bounds.minY > 500)
    }

    private func offsetFromTop(of string: String) -> CGFloat? {
        let range = (text as NSString).range(of: string)
        guard range.location != NSNotFound, let manager = preview.textView.layoutManager,
            let container = preview.textView.textContainer
        else { return nil }
        manager.ensureLayout(for: container)
        let glyph = manager.glyphIndexForCharacter(at: range.location)
        return manager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).minY
            - preview.scrollView.contentView.bounds.minY
    }

    @Test func pictureFitsWidthAndIsNotEnlarged() {
        let natural = NSSize(width: 800, height: 400)
        #expect(DiagramAttachmentCell.size(natural: natural, available: 400) == NSSize(width: 400, height: 200))
        #expect(DiagramAttachmentCell.size(natural: natural, available: 2000) == natural)
    }

    @Test func layoutFollowsViewWidth() async throws {
        await preview.show(fence("graph A"))
        let manager = try #require(preview.textView.layoutManager)
        let container = try #require(preview.textView.textContainer)
        func width() -> CGFloat {
            preview.layoutSubtreeIfNeeded()
            manager.ensureLayout(for: container)
            return manager.boundingRect(forGlyphRange: NSRange(location: 0, length: 1), in: container).width
        }
        #expect(abs(width() - 200) < 2)
        window.setContentSize(NSSize(width: 150, height: 400))
        #expect(width() < 120)
    }

    @Test func themeChangeRedrawsWithNewColors() async throws {
        await preview.show(fence("graph A"))
        window.appearance = NSAppearance(named: .darkAqua)
        for _ in 0..<200 where renderer.calls.count < 2 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(renderer.calls.map(\.theme.isDark) == [false, true])
        #expect(renderer.calls[0].theme.background != renderer.calls[1].theme.background)
    }

    @Test func pictureHasAccessibilityLabel() async {
        await preview.show(fence("graph A"))
        #expect(cells.first?.accessibilityLabel()?.isEmpty == false)
    }

    @Test func supersededDocumentDrawsOnlyItsRunningDiagram() async throws {
        renderer.holds = true
        let first = Task { await preview.show(fence("one") + "\n" + fence("two")) }
        for _ in 0..<200 where renderer.calls.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        let second = Task { await preview.show(fence("three")) }
        try await Task.sleep(for: .milliseconds(100))
        renderer.resume()
        await first.value
        await second.value
        #expect(renderer.texts == ["one", "three"])
        #expect(cells.count == 1)
    }

    @Test func themeChangeDuringFirstDrawRedraws() async throws {
        renderer.holds = true
        let update = Task { await preview.show(fence("graph A")) }
        for _ in 0..<200 where renderer.calls.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        window.appearance = NSAppearance(named: .darkAqua)
        try await Task.sleep(for: .milliseconds(100))
        renderer.resume()
        await update.value
        for _ in 0..<200 where renderer.calls.count < 2 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(renderer.calls.map(\.theme.isDark) == [false, true])
    }

    @Test func closingReleasesRenderer() async {
        await preview.show(fence("graph A"))
        preview.close()
        #expect(renderer.released == 1)
    }

    @Test func anchorMovesByLengthOfReplacedBlocks() {
        let old = [NSRange(location: 10, length: 20), NSRange(location: 50, length: 5)]
        let new = [NSRange(location: 10, length: 2), NSRange(location: 32, length: 30)]
        #expect(DiagramAnchor.moved(5, from: old, to: new) == 5)
        #expect(DiagramAnchor.moved(15, from: old, to: new) == 10)
        #expect(DiagramAnchor.moved(40, from: old, to: new) == 22)
        #expect(DiagramAnchor.moved(60, from: old, to: new) == 67)
        // Блок той же длины не менялся: позиция внутри него остаётся.
        let same = [NSRange(location: 10, length: 2), NSRange(location: 32, length: 5)]
        #expect(DiagramAnchor.moved(53, from: old, to: same) == 35)
    }
}
