import AppKit
import Core
import Testing

@testable import UI

@MainActor
@Suite struct DiagramWindowTests {
    private let preview: MarkdownPreviewView
    private let owner: NSWindow

    init() {
        preview = MarkdownPreviewView(
            path: RepoPath("docs/doc.md"), diagrams: DiagramLibrary(renderer: FakeDiagramRenderer()))
        owner = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 600, height: 400), styleMask: [.titled], backing: .buffered,
            defer: true)
        owner.isReleasedWhenClosed = false
        owner.contentView = preview
        preview.layoutSubtreeIfNeeded()
    }

    private func diagram(width: CGFloat, height: CGFloat) throws -> NSImage {
        let image = try #require(NSImage(data: FakeDiagramRenderer.pdf(width: width, height: height)))
        image.accessibilityDescription = "Mermaid diagram"
        return image
    }

    private func controller(width: CGFloat, height: CGFloat) throws -> DiagramWindowController {
        DiagramWindowController(
            diagram: try diagram(width: width, height: height), fileName: "doc.md", owner: nil, onClose: {})
    }

    /// Щелчок без цикла отслеживания мыши: он вложенный и в тестах недопустим.
    private func click(_ image: NSImage) {
        preview.textView(preview.textView, clickedOn: DiagramAttachmentCell(diagram: image), in: .zero, at: 0)
    }

    @Test func clickOpensWideDiagramAtNaturalSize() throws {
        click(try diagram(width: 4000, height: 120))
        let opened = try #require(preview.diagramWindow)
        defer { opened.close() }
        #expect(opened.window?.isVisible == true)
        #expect(opened.window?.title == "Diagram — doc.md")
        #expect(opened.scrollView.magnification == 1)
        #expect(opened.scrollView.documentView?.frame.size == NSSize(width: 4000, height: 120))
        let visible = opened.scrollView.contentView.bounds
        // Видно начало, остальное — прокруткой; по высоте схема стоит по центру.
        #expect(visible.minX == 0 && visible.width < 4000)
        #expect(abs(visible.midY - 60) < 1)
    }

    @Test func diagramCharacterInTextInvitesToClick() async throws {
        await preview.show("```mermaid\ngraph A\n```\n")
        let storage = try #require(preview.textView.textStorage)
        #expect(storage.attribute(.cursor, at: 0, effectiveRange: nil) as? NSCursor == .pointingHand)
        #expect((storage.attribute(.toolTip, at: 0, effectiveRange: nil) as? String)?.isEmpty == false)
        // Сам текст по-прежнему держит картинку, которую открывает щелчок.
        let attachment = try #require(storage.attribute(.attachment, at: 0, effectiveRange: nil) as? NSTextAttachment)
        #expect(attachment.attachmentCell is DiagramAttachmentCell)
    }

    @Test func otherAttachmentsDoNotOpenWindow() {
        preview.textView(preview.textView, clickedOn: NSTextAttachmentCell(), in: .zero, at: 0)
        #expect(preview.diagramWindow == nil)
    }

    @Test func secondClickReplacesWindow() throws {
        click(try diagram(width: 900, height: 900))
        let first = try #require(preview.diagramWindow)
        click(try diagram(width: 500, height: 500))
        let second = try #require(preview.diagramWindow)
        defer { second.close() }
        #expect(first !== second)
        #expect(first.window?.isVisible == false && second.window?.isVisible == true)
    }

    @Test func escapeClosesWindow() throws {
        click(try diagram(width: 900, height: 900))
        let window = try #require(preview.diagramWindow?.window)
        #expect(window.firstResponder === preview.diagramWindow?.scrollView.documentView)
        let escape = try #require(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53))
        window.sendEvent(escape)
        #expect(!window.isVisible)
        #expect(preview.diagramWindow == nil)
    }

    @Test func windowClosesWithTabAndWithProjectWindow() throws {
        click(try diagram(width: 900, height: 900))
        preview.close()
        #expect(preview.diagramWindow == nil)
        click(try diagram(width: 900, height: 900))
        let window = try #require(preview.diagramWindow?.window)
        owner.close()
        #expect(!window.isVisible)
        #expect(preview.diagramWindow == nil)
    }

    @Test func zoomKeepsCenterAndStaysInLimits() throws {
        let opened = try controller(width: 4000, height: 3000)
        let scroll = opened.scrollView
        scroll.contentView.scroll(to: NSPoint(x: 1000, y: 800))
        let before = scroll.contentView.bounds
        opened.diagramZoomIn(nil)
        let after = scroll.contentView.bounds
        #expect(abs(scroll.magnification - 1.25) < 0.001)
        #expect(abs(after.midX - before.midX) < 2 && abs(after.midY - before.midY) < 2)
        opened.diagramZoomOut(nil)
        #expect(abs(scroll.magnification - 1) < 0.001)
        for _ in 0..<30 { opened.diagramZoomOut(nil) }
        #expect(abs(scroll.magnification - scroll.minMagnification) < 0.001)
        for _ in 0..<60 { opened.diagramZoomIn(nil) }
        #expect(abs(scroll.magnification - scroll.maxMagnification) < 0.001)
    }

    @Test func menuItemsAreDisabledAtLimits() throws {
        let opened = try controller(width: 4000, height: 3000)
        let zoomIn = NSMenuItem(title: "", action: #selector(DiagramWindowController.diagramZoomIn(_:)), keyEquivalent: "")
        let zoomOut = NSMenuItem(title: "", action: #selector(DiagramWindowController.diagramZoomOut(_:)), keyEquivalent: "")
        #expect(opened.validateMenuItem(zoomIn) && opened.validateMenuItem(zoomOut))
        opened.scrollView.magnification = opened.scrollView.maxMagnification
        #expect(!opened.validateMenuItem(zoomIn) && opened.validateMenuItem(zoomOut))
        opened.scrollView.magnification = opened.scrollView.minMagnification
        #expect(opened.validateMenuItem(zoomIn) && !opened.validateMenuItem(zoomOut))
    }

    @Test func windowFitsScreenAndHasMinimum() {
        let screen = NSSize(width: 1000, height: 800)
        #expect(
            DiagramWindowController.contentSize(natural: NSSize(width: 4000, height: 500), screen: screen)
                == NSSize(width: 900, height: 500))
        #expect(
            DiagramWindowController.contentSize(natural: NSSize(width: 50, height: 50), screen: screen)
                == DiagramWindowController.minContentSize)
    }

    @Test func zoomCommandsAreInViewMenuWithShortcuts() throws {
        let registry = CommandRegistry.standard.registering(Command.markdownViewCommands + Command.diagramCommands)
        #expect(registry.catalog(keymap: .jetBrainsMacOS).issues.isEmpty)
        let commands = CommandController(registry: registry, keymap: .jetBrainsMacOS) {
            CommandContext(windows: nil, projectWindow: nil, keyWindow: nil)
        }
        let view = try #require(commands.makeMainMenu(appName: "App").items.first { $0.title == "View" }?.submenu)
        let items = view.items.filter { $0.title.hasPrefix("Zoom") }
        #expect(items.filter { !$0.isHidden }.map(\.keyEquivalent) == ["+", "-"])
        // ⌘= без ⇧ — та же клавиша, что ⌘+.
        let alias = try #require(items.first { $0.isHidden })
        #expect(alias.keyEquivalent == "=" && alias.allowsKeyEquivalentWhenHidden)
        #expect(alias.action == #selector(DiagramWindowController.diagramZoomIn(_:)))
        #expect(items.allSatisfy { $0.keyEquivalentModifierMask == .command })
    }
}
