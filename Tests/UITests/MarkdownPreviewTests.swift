import AppKit
import Core
import Testing

@testable import UI

private let sample = """
# Title `code`

Para **bold** *italic* ~~gone~~ [site](https://example.com) [next](other.md) [down](#second)
![remote](https://example.com/x.png)

- one
  1. nested
- [x] done
- [ ] todo

> quoted

```swift
let a = 1
let b = 2
```

| A | B |
|:--|--:|
| left | right |

---

## Second
"""

@MainActor
@Suite struct MarkdownRendererTests {
    private let rendering: MarkdownRendering

    init() {
        var renderer = MarkdownRenderer()
        rendering = renderer.render(MarkdownSource(sample))
    }

    private var string: String { rendering.text.string }

    private func attributes(at text: String) throws -> [NSAttributedString.Key: Any] {
        let range = (string as NSString).range(of: text)
        try #require(range.location != NSNotFound, "\(text) not rendered: \(string)")
        return rendering.text.attributes(at: range.location, effectiveRange: nil)
    }

    private func font(_ text: String) throws -> NSFont {
        try #require(try attributes(at: text)[.font] as? NSFont)
    }

    private func blocks(_ text: String) throws -> [NSTextBlock] {
        try #require(try attributes(at: text)[.paragraphStyle] as? NSParagraphStyle).textBlocks
    }

    @Test func headingsAreLargerAndAnchored() throws {
        #expect(try font("Title").pointSize > font("Para").pointSize)
        #expect(try font("Second").pointSize > font("Para").pointSize)
        #expect(rendering.anchors["second"] == (string as NSString).range(of: "Second").location)
        #expect(rendering.anchors["title-code"] == 0)
    }

    @Test func inlineStyles() throws {
        #expect(try font("bold").fontDescriptor.symbolicTraits.contains(.bold))
        #expect(try font("italic").fontDescriptor.symbolicTraits.contains(.italic))
        #expect(try attributes(at: "gone")[.strikethroughStyle] != nil)
        #expect(try font("code").isFixedPitch)
        #expect(try attributes(at: "site")[.link] as? String == "https://example.com")
        #expect(try attributes(at: "next")[.link] as? String == "other.md")
        #expect(!string.contains("**") && !string.contains("~~"))
    }

    @Test func remoteImageShowsAltText() {
        #expect(string.contains("[remote]"))
    }

    @Test func listsHaveMarkersAndTaskBoxes() {
        #expect(string.contains("•\tone"))
        #expect(string.contains("1.\tnested"))
        #expect(string.contains("☑\tdone"))
        #expect(string.contains("☐\ttodo"))
    }

    @Test func blocksUseTextBlocks() throws {
        #expect(try !blocks("quoted").isEmpty)
        #expect(try font("let a").isFixedPitch)
        #expect(try blocks("let a").first === blocks("let b").first)
        let first = try #require(try blocks("A\n").first as? NSTextTableBlock)
        let last = try #require(try blocks("right").first as? NSTextTableBlock)
        #expect(first.table === last.table)
        #expect((last.startingRow, last.startingColumn) == (1, 1))
        #expect(try (attributes(at: "right")[.paragraphStyle] as? NSParagraphStyle)?.alignment == .right)
    }

    @Test func emptyTableCellsKeepTheirPlace() {
        var renderer = MarkdownRenderer()
        let text = renderer.render(MarkdownSource("| | B | C |\n|--|--|--|\n| | value | |\n| x | | z |\n| y | | |")).text
        var cells: [[Int]: String] = [:]
        text.enumerateAttribute(.paragraphStyle, in: NSRange(location: 0, length: text.length)) { value, range, _ in
            guard let block = (value as? NSParagraphStyle)?.textBlocks.last as? NSTextTableBlock else { return }
            let content = (text.string as NSString).substring(with: range)
            for (offset, line) in content.split(separator: "\n", omittingEmptySubsequences: false).dropLast().enumerated()
            where offset == 0 {
                cells[[block.startingRow, block.startingColumn]] = String(line)
            }
        }
        #expect(cells.count == 12, "\(cells)")
        #expect(cells[[0, 1]] == "B")
        #expect(cells[[1, 0]] == "")
        #expect(cells[[1, 1]] == "value")
        #expect(cells[[2, 2]] == "z")
        #expect(cells[[3, 2]] == "")
    }

    @Test func imageWithoutAltShowsItsAddress() {
        var renderer = MarkdownRenderer()
        #expect(renderer.render(MarkdownSource("![](https://x.y/a.png)")).text.string == "[https://x.y/a.png]")
    }

    @Test func emptyDocumentRendersNothing() {
        var renderer = MarkdownRenderer()
        #expect(renderer.render(MarkdownSource("")).text.length == 0)
    }
}

private struct Files: TextFileAccess {
    let files: [RepoPath: [UInt8]]

    func read(_ path: RepoPath, maxBytes: Int) async throws(EditorFileError) -> FileReadResult {
        guard let bytes = files[path] else { throw EditorFileError(kind: .notFound, message: "нет") }
        return .content(bytes)
    }

    func write(_ bytes: [UInt8], to path: RepoPath) async throws(EditorFileError) {}
}

@MainActor
@Suite(.serialized) struct MarkdownPaneTests {
    private struct Fixture {
        let session: EditorSession
        let pane: MarkdownPane
        let model: MarkdownViewModeModel
        let window: NSWindow
        let opened: Box
    }

    private final class Box {
        var paths: [RepoPath] = []
        var urls: [URL] = []
    }

    private func fixture(_ mode: MarkdownViewMode = .split, text: String = "# Heading\n") async throws -> Fixture {
        let session = EditorSession(files: Files(files: ["a.md": Array(text.utf8)]), baseline: nil)
        await session.open("a.md")
        let document = try #require(session.selected)
        let model = MarkdownViewModeModel()
        model.select(mode)
        let opened = Box()
        let pane = MarkdownPane(
            editor: EditorPane(document: document, session: session), mode: model, session: session,
            openFile: { opened.paths.append($0) }, openURL: { opened.urls.append($0) },
            refresh: DelayedRefresh(delay: .milliseconds(10)))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 800, height: 400), styleMask: [.titled], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        pane.frame = window.contentLayoutRect
        window.contentView = pane
        pane.layoutSubtreeIfNeeded()
        return Fixture(session: session, pane: pane, model: model, window: window, opened: opened)
    }

    private func wait(_ condition: () -> Bool) async {
        for _ in 0..<500 where !condition() { try? await Task.sleep(for: .milliseconds(10)) }
    }

    @Test func splitGivesBothSidesRoom() async throws {
        let f = try await fixture()
        f.window.orderFrontRegardless()
        defer { f.window.orderOut(nil) }
        for mode in [MarkdownViewMode.split, .source, .split, .preview, .split] {
            f.pane.apply(mode)
            f.pane.layoutSubtreeIfNeeded()
            let widths = (f.pane.editor.frame.width, f.pane.preview.frame.width)
            if mode == .split {
                #expect(widths.0 > 300 && widths.1 > 300, "\(widths)")
            } else {
                #expect((mode == .source ? widths.0 : widths.1) > 700, "\(mode) \(widths)")
            }
        }
    }

    @Test func draggedDividerPositionSurvivesModeSwitch() async throws {
        let f = try await fixture()
        f.pane.split.moveDivider(to: 600)
        f.pane.split.layoutSubtreeIfNeeded()
        f.pane.apply(.source)
        f.pane.apply(.split)
        #expect(abs(f.pane.editor.frame.width - 600) < 2, "\(f.pane.editor.frame.width)")
    }

    @Test func modesShowSourceAndPreview() async throws {
        let f = try await fixture()
        #expect(!f.pane.editor.isHidden && !f.pane.preview.isHidden)
        f.pane.apply(.source)
        #expect(!f.pane.editor.isHidden && f.pane.preview.isHidden)
        f.pane.apply(.preview)
        #expect(f.pane.editor.isHidden && !f.pane.preview.isHidden)
    }

    @Test func previewRendersAndFollowsTyping() async throws {
        let f = try await fixture()
        await wait { f.pane.preview.textView.string == "Heading" }
        #expect(f.pane.preview.textView.string == "Heading")
        f.pane.editor.textView.insertText("new text\n\n", replacementRange: NSRange(location: 0, length: 0))
        await wait { f.pane.preview.textView.string.hasPrefix("new text") }
        #expect(f.pane.preview.textView.string == "new text\nHeading")
    }

    @Test func previewModeMovesFocusAndKeepsTheBuffer() async throws {
        let f = try await fixture()
        f.pane.focus()
        #expect(f.window.firstResponder === f.pane.editor.textView)
        f.pane.editor.textView.insertText("x", replacementRange: NSRange(location: 0, length: 0))
        f.pane.apply(.preview)
        #expect(f.window.firstResponder === f.pane.preview.textView)
        f.pane.editor.focus()
        #expect(f.window.firstResponder === f.pane.preview.textView)
        #expect(f.pane.editor.textView.string == "x# Heading\n")
        #expect(f.session.hasUnsavedChanges)
        f.pane.apply(.split)
        f.pane.focus()
        #expect(f.window.firstResponder === f.pane.editor.textView)
    }

    @Test func openingAtPositionLeavesPreviewMode() async throws {
        let f = try await fixture(.preview)
        f.session.reveal(TextPosition(line: 1, column: 1), in: "a.md")
        await wait { f.model.mode == .split }
        #expect(f.model.mode == .split)
        #expect(!f.pane.editor.isHidden)
    }

    @Test func openingClosedFileAtPositionLeavesPreviewMode() async throws {
        let session = EditorSession(files: Files(files: ["a.md": Array("# A\n".utf8)]), baseline: nil)
        let model = MarkdownViewModeModel()
        model.select(.preview)
        let container = EditorPanesContainer(session: session, reader: NoDiffs(), markdownMode: model)
        await session.open("a.md", at: TextPosition(line: 1, column: 1))
        await wait { model.mode == .split }
        #expect(model.mode == .split)
        #expect((container.shown as? MarkdownPane)?.editor.isHidden == false)
    }

    @Test func findCommandWorksFromPreview() async throws {
        let f = try await fixture(.preview)
        f.pane.focus()
        var responder: NSResponder? = f.window.firstResponder
        while let current = responder, !current.responds(to: #selector(EditorPane.editorFind(_:))) {
            responder = current.nextResponder
        }
        #expect(responder === f.pane.preview)
    }

    @Test func linksOpenInBrowserOrEditor() async throws {
        let f = try await fixture(.preview)
        for link in ["https://example.com/", "docs/b.md", "javascript:alert(1)"] {
            _ = f.pane.preview.textView(f.pane.preview.textView, clickedOnLink: link, at: 0)
        }
        #expect(f.opened.urls.map(\.absoluteString) == ["https://example.com/"])
        #expect(f.opened.paths == ["docs/b.md"])
    }

    @Test func syncsPreviewScrollWithSource() async throws {
        let text = (1...200).map { "paragraph \($0)\n" }.joined(separator: "\n")
        let f = try await fixture(text: text)
        await wait { f.pane.preview.textView.string.contains("paragraph 200") }
        let clip = f.pane.editor.sourceScrollView.contentView
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: f.pane.editor.textView.frame.height))
        await wait { f.pane.preview.scrollView.contentView.bounds.minY > 0 }
        #expect(f.pane.preview.scrollView.contentView.bounds.minY > 0)
    }

    private func ratio(_ clip: NSClipView, content: CGFloat) -> CGFloat {
        clip.bounds.minY / max(content - clip.bounds.height, 1)
    }

    /// Длинный документ с заголовками, кодом и эмодзи: высоты строк слева и справа разные.
    private func scrollFixture() async throws -> Fixture {
        let text = (1...150).map { "## Heading \($0) 📦\n\nparagraph \($0)\n\n```\ncode \($0)\n```\n" }.joined(separator: "\n")
        let f = try await fixture(text: text)
        await wait { f.pane.preview.textView.string.contains("paragraph 150") }
        return f
    }

    @Test func syncsSourceScrollWithPreview() async throws {
        let f = try await scrollFixture()
        let source = f.pane.editor.sourceScrollView.contentView
        let preview = f.pane.preview.scrollView.contentView
        let left = source.bounds.minX
        for part in [0.25, 0.5, 0.9, 0.4] {
            let target = (f.pane.preview.contentHeight - preview.bounds.height) * part
            preview.scroll(to: NSPoint(x: 0, y: target))
            // Панель, которую крутят, не сдвигается ответной синхронизацией — и позже тоже.
            try await Task.sleep(for: .milliseconds(100))
            #expect(abs(preview.bounds.minY - target) < 1, "\(part): \(preview.bounds.minY) != \(target)")
            let actual = ratio(source, content: f.pane.editor.textView.frame.height)
            #expect(abs(actual - part) < 0.05, "\(part): \(actual)")
        }
        #expect(source.bounds.minX == left)
        preview.scroll(to: .zero)
        #expect(source.bounds.minY <= 0.5)
    }

    @Test func scrollingSourceIsNotPulledBackByPreview() async throws {
        let f = try await scrollFixture()
        let source = f.pane.editor.sourceScrollView.contentView
        let preview = f.pane.preview.scrollView.contentView
        preview.scroll(to: NSPoint(x: 0, y: 3000))
        // Пользователь начал крутить исходник.
        NotificationCenter.default.post(
            name: NSScrollView.willStartLiveScrollNotification, object: f.pane.editor.sourceScrollView)
        defer {
            NotificationCenter.default.post(
                name: NSScrollView.didEndLiveScrollNotification, object: f.pane.editor.sourceScrollView)
        }
        let start = source.bounds.minY
        for step in 1...8 {
            let y = start - CGFloat(step) * 60
            source.scroll(to: NSPoint(x: source.bounds.minX, y: y))
            try await Task.sleep(for: .milliseconds(100))
            // TextKit 2 уточняет высоты строк выше и сам сдвигает текст на строку-другую.
            #expect(abs(source.bounds.minY - y) < 40, "\(source.bounds.minY) != \(y)")
            let expected = ratio(source, content: f.pane.editor.textView.frame.height)
            let actual = ratio(preview, content: f.pane.preview.contentHeight)
            #expect(abs(actual - expected) < 0.05, "\(actual) != \(expected)")
        }
    }

    /// Переход курсора в исходнике после прокрутки предпросмотра возвращает ведущую роль исходнику.
    @Test func caretMoveInSourceBringsPreviewBack() async throws {
        let f = try await scrollFixture()
        let preview = f.pane.preview.scrollView.contentView
        preview.scroll(to: NSPoint(x: 0, y: 6000))
        try await Task.sleep(for: .milliseconds(100))
        let text = f.pane.editor.textView
        text.setSelectedRange(NSRange(location: 0, length: 0))
        text.scrollRangeToVisible(NSRange(location: 0, length: 0))
        await wait { preview.bounds.minY < 100 }
        #expect(preview.bounds.minY < 100, "\(preview.bounds.minY)")
    }

    @Test func rerenderAndResizeDoNotScrollTheSource() async throws {
        let f = try await scrollFixture()
        let source = f.pane.editor.sourceScrollView.contentView
        source.scroll(to: NSPoint(x: source.bounds.minX, y: 1500))
        await f.pane.preview.show("# Short\n")
        #expect(abs(source.bounds.minY - 1500) < 1, "\(source.bounds.minY)")
        await f.pane.preview.show(f.pane.editor.textView.string)
        f.pane.split.moveDivider(to: 550)
        f.pane.split.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(100))
        #expect(abs(source.bounds.minY - 1500) < 1, "\(source.bounds.minY)")
    }

    @Test func showDiffIsReachableFromPreview() async throws {
        let f = try await fixture(.preview)
        let target = f.pane.supplementalTarget(forAction: #selector(EditorPane.showDiff(_:)), sender: nil)
        #expect(target as? EditorPane === f.pane.editor)
    }

    /// Split с настоящей вкладкой: набор перерисовывает только изменённую схему, закрытие
    /// вкладки освобождает рисовальщик.
    @Test func splitTabDrawsDiagramsFollowsTypingAndReleasesOnClose() async throws {
        let text = "```mermaid\nfirst\n```\n\n```mermaid\nsecond\n```\n"
        let session = EditorSession(files: Files(files: ["a.md": Array(text.utf8)]), baseline: nil)
        let renderer = FakeDiagramRenderer()
        let model = MarkdownViewModeModel()
        model.select(.split)
        let container = EditorPanesContainer(
            session: session, reader: NoDiffs(), markdownMode: model, diagrams: DiagramLibrary(renderer: renderer))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: 500), styleMask: [.titled], backing: .buffered,
            defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = container
        await session.open("a.md")
        await wait { renderer.texts.count == 2 }
        let pane = try #require(container.shown as? MarkdownPane)
        let end = (pane.editor.textView.string as NSString).range(of: "second")
        pane.editor.textView.insertText(" edited", replacementRange: NSRange(location: NSMaxRange(end), length: 0))
        await wait { renderer.texts.count == 3 }
        #expect(renderer.texts == ["first", "second", "second edited"])
        #expect(renderer.released == 0)
        _ = await session.close("a.md", resolving: .discard)
        await wait { renderer.released == 1 }
        #expect(renderer.released == 1)
    }

    @Test func containerWrapsOnlyMarkdownFiles() async throws {
        let session = EditorSession(files: Files(files: ["a.md": [], "b.txt": []]), baseline: nil)
        let container = EditorPanesContainer(session: session, reader: NoDiffs())
        await session.open("a.md")
        await wait { container.shown is MarkdownPane }
        #expect(container.shown is MarkdownPane)
        await session.open("b.txt")
        await wait { container.shown is EditorPane }
        #expect(container.shown is EditorPane)
    }
}

@MainActor
@Suite struct MarkdownCommandTests {
    @Test func viewMenuItemsWithoutShortcutsNeedAProjectWindow() throws {
        let registry = CommandRegistry.standard.registering(Command.markdownViewCommands)
        #expect(registry.catalog(keymap: .jetBrainsMacOS).issues.isEmpty)
        let controller = CommandController(registry: registry, keymap: .jetBrainsMacOS) {
            CommandContext(windows: nil, projectWindow: nil, keyWindow: nil)
        }
        let view = try #require(controller.makeMainMenu(appName: "App").items.first { $0.title == "View" }?.submenu)
        let items = view.items.filter { $0.title.hasPrefix("Markdown") }
        #expect(items.map(\.title) == ["Markdown: Source", "Markdown: Split", "Markdown: Preview"])
        #expect(items.allSatisfy { $0.keyEquivalent.isEmpty && !controller.validateMenuItem($0) })
    }
}

private struct NoDiffs: DiffReading {
    func diff(_ target: DiffTarget, paths: [RepoPath], contextLines: Int) async throws -> [FileDiff] { [] }
    func content(of path: RepoPath, at version: FileVersion) async throws -> [UInt8] { [] }
}
