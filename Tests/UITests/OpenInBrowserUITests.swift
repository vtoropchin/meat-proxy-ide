import AppKit
import Core
import Testing
@testable import UI

private struct MemoryTextFiles: TextFileAccess {
    var files: [RepoPath: [UInt8]]

    func read(_ path: RepoPath, maxBytes: Int) async throws(EditorFileError) -> FileReadResult {
        guard let bytes = files[path] else { throw EditorFileError(kind: .notFound, message: "нет") }
        return .content(bytes)
    }

    func write(_ bytes: [UInt8], to path: RepoPath) async throws(EditorFileError) {
        throw EditorFileError(kind: .other, message: "диск только для чтения")
    }
}

private struct NoBrowserDiffs: DiffReading {
    func diff(_ target: DiffTarget, paths: [RepoPath], contextLines: Int) async throws -> [FileDiff] { [] }
    func content(of path: RepoPath, at version: FileVersion) async throws -> [UInt8] { [] }
}

/// Браузеры теста: что установлено и что открывали.
@MainActor
final class RecordingBrowsers: WebBrowserOpening {
    static let safari = WebBrowser(id: "com.apple.Safari", name: "Safari")
    static let firefox = WebBrowser(id: "org.mozilla.firefox", name: "Firefox")

    var installed = [firefox, safari]
    private(set) var opened: [(path: String, browser: WebBrowser?)] = []

    func installedApplications() -> [WebBrowserCandidate] {
        installed.map { WebBrowserCandidate(browser: $0, opensHTTP: true, opensHTML: true) }
    }

    func open(fileAtPath path: String, in browser: WebBrowser?) async throws(WebBrowserError) {
        opened.append((path, browser))
    }
}

/// Окно проекта с браузерами теста и файлами в памяти.
@MainActor
private struct Fixture {
    let browsers = RecordingBrowsers()
    let window: MainWindowController

    init() {
        var environment = ProjectWindowEnvironment(panels: .standard, layoutStore: MemoryLayoutStore()) { project in
            Repository(root: RepositoryRoot(path: project.path), git: StubGit())
        }
        environment.makeEditor = { _, _ in
            EditorSession(
                files: MemoryTextFiles(files: ["a.html": Array("<p>".utf8), "b.txt": Array("b".utf8)]), baseline: nil)
        }
        environment.webBrowsers = browsers
        window = MainWindowController(
            project: ProjectLocation(path: "/tmp/meatproxyide-browser-test"), environment: environment)
        window.window?.setFrameAutosaveName("")
    }

    var editor: EditorSession { window.context.editor }
}

private func settle() async {
    for _ in 0..<50 { await Task.yield() }
}

/// View ▸ Open in Browser ▸ Default Browser (⌥F2) и браузеры.
@MainActor
@Suite(.serialized) struct OpenInBrowserCommandTests {
    private func controller(_ fixture: Fixture) -> CommandController {
        let registry = CommandRegistry.standard.registering(
            Command.openInBrowserCommands([RecordingBrowsers.safari, RecordingBrowsers.firefox]))
        return CommandController(registry: registry, keymap: .jetBrainsMacOS) {
            CommandContext(windows: nil, projectWindow: fixture.window)
        }
    }

    private func submenu(_ controller: CommandController) throws -> NSMenu {
        let menu = controller.makeMainMenu(appName: "App")
        let view = try #require(menu.items.first { $0.title == "View" }?.submenu)
        return try #require(view.items.first { $0.title == "Open in Browser" }?.submenu)
    }

    @Test func viewMenuHasSubmenuWithDefaultBrowserAndBrowsers() throws {
        let fixture = Fixture()
        defer { fixture.window.close() }
        let controller = controller(fixture)
        let submenu = try submenu(controller)
        #expect(submenu.items.map(\.title) == ["Default Browser", "Safari", "Firefox"])
        let f2 = String(Character(UnicodeScalar(NSF2FunctionKey)!))
        #expect(submenu.items[0].keyEquivalent == f2)
        #expect(submenu.items[0].keyEquivalentModifierMask == [.option])
        #expect(submenu.items[1].keyEquivalent == "")
        #expect(controller.catalog.issues.isEmpty)
    }

    @Test func disabledWithoutHTMLTab() async throws {
        let fixture = Fixture()
        defer { fixture.window.close() }
        let controller = controller(fixture)
        let items = try submenu(controller).items
        #expect(items.allSatisfy { !controller.validateMenuItem($0) })
        await fixture.editor.open("b.txt")
        #expect(items.allSatisfy { !controller.validateMenuItem($0) })
        await fixture.editor.open("a.html")
        #expect(items.allSatisfy { controller.validateMenuItem($0) })
    }

    @Test func commandsOpenTheSelectedFile() async throws {
        let fixture = Fixture()
        defer { fixture.window.close() }
        let controller = controller(fixture)
        await fixture.editor.open("a.html")
        #expect(controller.perform(.openInDefaultBrowser))
        await settle()
        #expect(controller.perform("openInBrowser.org.mozilla.firefox"))
        await settle()
        #expect(fixture.browsers.opened.map(\.path) == Array(repeating: "/tmp/meatproxyide-browser-test/a.html", count: 2))
        #expect(fixture.browsers.opened.map(\.browser) == [nil, RecordingBrowsers.firefox])
    }
}

/// Панель иконок браузеров над HTML-вкладкой.
@MainActor
@Suite(.serialized) struct BrowserIconBarTests {
    private struct Area {
        let session: EditorSession
        let container: EditorPanesContainer
        let window: NSWindow
        let opened: Box
    }

    private final class Box {
        var opened: [(RepoPath, WebBrowser)] = []
    }

    private func area(browsers: [WebBrowser] = [RecordingBrowsers.safari, RecordingBrowsers.firefox]) -> Area {
        let session = EditorSession(
            files: MemoryTextFiles(files: ["a.html": [], "c.HTM": [], "b.txt": []]), baseline: nil)
        let box = Box()
        let container = EditorPanesContainer(
            session: session, reader: NoBrowserDiffs(), browsers: browsers,
            openInBrowser: { box.opened.append(($0, $1)) })
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 800, height: 400), styleMask: [.titled], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = container
        return Area(session: session, container: container, window: window, opened: box)
    }

    @Test func shownOnlyForHTMLTabs() async throws {
        let area = area()
        defer { area.window.close() }
        #expect(area.container.browserBar == nil)
        await area.session.open("a.html")
        await settle()
        let bar = try #require(area.container.browserBar)
        #expect(area.container.subviews.last === bar)
        await area.session.open("b.txt")
        await settle()
        #expect(area.container.browserBar == nil)
        #expect(bar.superview == nil)
        await area.session.open("c.HTM")
        await settle()
        #expect(area.container.subviews.last === area.container.browserBar)
        area.session.close("c.HTM")
        area.session.close("b.txt")
        area.session.close("a.html")
        await settle()
        #expect(area.container.browserBar == nil)
    }

    @Test func staysOnTopWhenSwitchingBetweenHTMLTabs() async {
        let area = area()
        defer { area.window.close() }
        await area.session.open("a.html")
        await area.session.open("c.HTM")
        await settle()
        #expect(area.container.browserBar != nil)
        #expect(area.container.subviews.last === area.container.browserBar)
        #expect(area.container.subviews.count == 2)
    }

    @Test func clickOpensTheSelectedFileInThatBrowser() async throws {
        let area = area()
        defer { area.window.close() }
        await area.session.open("a.html")
        await settle()
        let bar = try #require(area.container.browserBar)
        #expect(bar.buttons.map(\.toolTip) == ["Open in Safari", "Open in Firefox"])
        bar.buttons[1].performClick(nil)
        #expect(area.opened.opened.map(\.0) == ["a.html"])
        #expect(area.opened.opened.map(\.1) == [RecordingBrowsers.firefox])
        #expect(ButtonTooltipAudit.violations(in: bar).isEmpty)
        #expect(ButtonTooltipAudit.hoverViolations(in: bar).isEmpty)
    }

    /// Текст под панелью — первый респондер и ставит I-курсор в `mouseMoved`: над панелью не ставит.
    @Test func textUnderTheBarKeepsTheArrow() async throws {
        // I-курсор `NSTextView` ставит только у обычного приложения (политика `.regular`).
        let policy = NSApplication.shared.activationPolicy()
        NSApp.setActivationPolicy(.regular)
        let area = area()
        defer {
            area.window.close()
            NSApp.setActivationPolicy(policy)
        }
        area.window.acceptsMouseMovedEvents = true
        area.window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        await area.session.open("a.html")
        await settle()
        area.window.layoutIfNeeded()
        let bar = try #require(area.container.browserBar)
        let text = try #require(area.container.subviews.first.flatMap { firstText(in: $0) })
        #expect(text.textLayoutManager != nil)
        area.window.makeFirstResponder(text)
        func move(to point: NSPoint) throws {
            let event = try #require(
                NSEvent.mouseEvent(
                    with: .mouseMoved, location: point, modifierFlags: [], timestamp: 0,
                    windowNumber: area.window.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0))
            area.window.sendEvent(event)
        }
        // Стрелку ставит сама панель (`cursorUpdate`); текст под ней её не перебивает.
        NSCursor.arrow.set()
        try move(to: bar.convert(NSPoint(x: bar.bounds.midX, y: bar.bounds.midY), to: nil))
        #expect(NSCursor.current == NSCursor.arrow)
        NSCursor.arrow.set()
        try move(to: text.convert(NSPoint(x: text.visibleRect.midX, y: text.visibleRect.midY), to: nil))
        #expect(NSCursor.current == NSCursor.iBeam)
    }

    private func firstText(in view: NSView) -> NSTextView? {
        if let t = view as? NSTextView { return t }
        for s in view.subviews { if let t = firstText(in: s) { return t } }
        return nil
    }

    @Test func pointerOverTheBarIsAnArrow() async throws {
        let area = area()
        defer { area.window.close() }
        await area.session.open("a.html")
        await settle()
        let bar = try #require(area.container.browserBar)
        bar.updateTrackingAreas()
        let options = bar.trackingAreas.filter { $0.owner === bar }.map(\.options)
        #expect(options.contains { $0.contains(.cursorUpdate) && $0.contains(.mouseMoved) })
        let event = try #require(
            NSEvent.mouseEvent(
                with: .mouseMoved, location: .zero, modifierFlags: [], timestamp: 0,
                windowNumber: area.window.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0))
        NSCursor.iBeam.set()
        bar.cursorUpdate(with: event)
        #expect(NSCursor.current == NSCursor.arrow)
        NSCursor.iBeam.set()
        bar.mouseMoved(with: event)
        #expect(NSCursor.current == NSCursor.arrow)
    }

    /// Строка поиска (⌘F) не должна оказаться под панелью иконок.
    @Test func movesBelowTheFindBar() async throws {
        let area = area()
        defer { area.window.close() }
        area.window.orderFrontRegardless()
        await area.session.open("a.html")
        await settle()
        let bar = try #require(area.container.browserBar)
        let pane = try #require(area.container.shown as? EditorPane)
        let show = NSMenuItem()
        show.tag = NSTextFinder.Action.showReplaceInterface.rawValue
        area.window.makeFirstResponder(pane.textView)
        pane.textView.performTextFinderAction(show)
        for _ in 0..<50 where !pane.sourceScrollView.isFindBarVisible { try await Task.sleep(for: .milliseconds(20)) }
        area.container.layoutSubtreeIfNeeded()
        let findBar = try #require(pane.sourceScrollView.findBarView)
        let findFrame = area.container.convert(findBar.bounds, from: findBar)
        #expect(!findFrame.isEmpty)
        #expect(!bar.frame.intersects(findFrame), "\(bar.frame) \(findFrame)")
    }

    @Test func noBarWithoutInstalledBrowsers() async {
        let area = area(browsers: [])
        defer { area.window.close() }
        await area.session.open("a.html")
        await settle()
        #expect(area.container.browserBar == nil)
    }
}

/// Ошибки открытия из окна проекта.
@MainActor
@Suite(.serialized) struct OpenInBrowserFailureTests {
    @Test func failedSaveIsShownAndNothingOpens() async throws {
        let fixture = Fixture()
        defer { fixture.window.close() }
        var failures: [OpenInBrowser.Failure] = []
        fixture.window.context.presentBrowserFailure = { failures.append($0) }
        await fixture.editor.open("a.html")
        fixture.editor.document(for: "a.html")?.textSource = { "<b>" }
        fixture.editor.markEdited("a.html")
        await fixture.window.context.openInBrowser(["a.html"], in: nil).value
        #expect(failures == [.notSaved("a.html", "диск только для чтения")])
        #expect(fixture.browsers.opened.isEmpty)
        let text = BrowserFailureText.message(try #require(failures.first))
        #expect(text.contains("диск только для чтения"))
    }
}
