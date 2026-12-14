import Core
import Testing

/// Файлы в памяти; запись можно заставить упасть или задержать.
private actor MemoryFiles: TextFileAccess {
    var files: [RepoPath: [UInt8]] = [:]
    var writes = 0
    private var failure: EditorFileError?
    private var held = false
    private var pending = 0

    func set(_ path: RepoPath, _ text: String) { files[path] = Array(text.utf8) }
    func text(_ path: RepoPath) -> String? { files[path].map { String(decoding: $0, as: UTF8.self) } }
    func failWrites(_ message: String) { failure = EditorFileError(kind: .other, message: message) }
    func holdWrites() { held = true }
    func releaseWrites() { held = false }
    var waitingWrites: Int { pending }

    func read(_ path: RepoPath, maxBytes: Int) async throws(EditorFileError) -> FileReadResult {
        guard let bytes = files[path] else { throw EditorFileError(kind: .notFound, message: "нет файла") }
        return .content(bytes)
    }

    func write(_ bytes: [UInt8], to path: RepoPath) async throws(EditorFileError) {
        pending += 1
        defer { pending -= 1 }
        while held { try? await Task.sleep(for: .milliseconds(1)) }
        if let failure { throw failure }
        writes += 1
        files[path] = bytes
    }
}

/// Браузеры под управлением теста: что установлено и что открывали.
@MainActor
private final class FakeBrowsers: WebBrowserOpening {
    var installed: [WebBrowser] = []
    var failure: WebBrowserError?
    private(set) var opened: [(path: String, browser: WebBrowser?)] = []
    var onOpen: () -> Void = {}

    /// Приложения системы; `installed` — те из них, что открывают и http, и .html.
    var applications: [WebBrowserCandidate]?

    func installedApplications() -> [WebBrowserCandidate] {
        applications ?? installed.map { WebBrowserCandidate(browser: $0, opensHTTP: true, opensHTML: true) }
    }

    func open(fileAtPath path: String, in browser: WebBrowser?) async throws(WebBrowserError) {
        onOpen()
        if let failure { throw failure }
        opened.append((path, browser))
    }
}

@Suite struct HTMLFileTests {
    @Test(arguments: ["a.html", "dir/b.HTM", "c.XHtml", "d.min.html"])
    func matchesHTMLExtensionsWithoutCase(_ path: String) {
        #expect(HTMLFile.matches(RepoPath(path)))
    }

    @Test(arguments: ["a.md", "html", ".html", "a.htmlx", "a.php", "dir.html/readme", "a."])
    func rejectsOtherNames(_ path: String) {
        #expect(!HTMLFile.matches(RepoPath(path)))
    }
}

@Suite struct WebBrowserOrderTests {
    @Test func knownBrowsersComeFirstThenOthersByName() {
        let zen = WebBrowser(id: "app.zen", name: "Zen")
        let aloha = WebBrowser(id: "app.aloha", name: "aloha")
        let firefox = WebBrowser(id: "org.mozilla.firefox", name: "Firefox")
        let safari = WebBrowser(id: "com.apple.Safari", name: "Safari")
        let chrome = WebBrowser(id: "com.google.Chrome", name: "Google Chrome")
        let yandex = WebBrowser(id: "ru.yandex.desktop.yandex-browser", name: "Yandex")
        #expect(
            WebBrowser.ordered([zen, yandex, firefox, aloha, chrome, safari])
                == [safari, chrome, firefox, yandex, aloha, zen])
    }

    @Test func knownOrderListsAllNamedBrowsers() {
        let names = ["Safari", "Chrome", "Firefox", "Edge", "Opera", "Brave", "Vivaldi", "Arc", "Yandex"]
        #expect(WebBrowser.knownBrowserIDs.count == names.count)
        let shuffled = WebBrowser.knownBrowserIDs.enumerated().reversed()
            .map { WebBrowser(id: $0.element, name: "B\($0.offset)") }
        #expect(WebBrowser.ordered(shuffled).map(\.id) == WebBrowser.knownBrowserIDs)
    }

    @Test func duplicatedApplicationIsListedOnce() {
        let safari = WebBrowser(id: "com.apple.Safari", name: "Safari")
        #expect(WebBrowser.ordered([safari, safari]) == [safari])
    }
}

@MainActor
@Suite struct WebBrowserSelectionTests {
    private func candidate(_ id: String, http: Bool = true, html: Bool = true) -> WebBrowserCandidate {
        WebBrowserCandidate(browser: WebBrowser(id: id, name: id), opensHTTP: http, opensHTML: html)
    }

    @Test func browserMustOpenHTTPAndHTMLToo() {
        let browsers = FakeBrowsers()
        browsers.applications = [
            candidate("app.zen"), candidate("app.httpsOnly", http: false), candidate("app.noHTML", html: false),
            candidate("com.apple.Safari"),
        ]
        #expect(OpenInBrowser(browsers: browsers).installedBrowsers.map(\.id) == ["com.apple.Safari", "app.zen"])
    }

    /// iTerm заявляет и https, и http, и .html, но браузером не является.
    @Test func knownNonBrowsersAreLeftOut() {
        let browsers = FakeBrowsers()
        browsers.applications = [candidate("com.googlecode.iterm2"), candidate("org.mozilla.firefox")]
        #expect(OpenInBrowser(browsers: browsers).installedBrowsers.map(\.id) == ["org.mozilla.firefox"])
    }
}

@MainActor
@Suite struct OpenInBrowserTests {
    private let files = MemoryFiles()
    private let browsers = FakeBrowsers()
    private let root = RepositoryRoot(path: "/repo")
    private let safari = WebBrowser(id: "com.apple.Safari", name: "Safari")

    private func editor(_ paths: [RepoPath] = []) async -> EditorSession {
        for path in paths { await files.set(path, "disk") }
        let editor = EditorSession(files: files, baseline: nil)
        for path in paths { await editor.open(path) }
        return editor
    }

    private func edit(_ editor: EditorSession, _ path: RepoPath, _ text: String) {
        editor.document(for: path)?.textSource = { text }
        editor.markEdited(path)
    }

    private func open(
        _ path: RepoPath, in browser: WebBrowser?, _ editor: EditorSession, isBlocked: Bool = false
    ) async -> OpenInBrowser.Failure? {
        await OpenInBrowser(browsers: browsers)(
            path, in: browser, root: root, editor: editor, isBlocked: { _ in isBlocked })
    }

    @Test func listsInstalledBrowsersInOrder() {
        let zen = WebBrowser(id: "app.zen", name: "Zen")
        browsers.installed = [zen, safari]
        #expect(OpenInBrowser(browsers: browsers).installedBrowsers == [safari, zen])
    }

    @Test func opensFileOfTheRepositoryByAbsolutePath() async {
        let editor = await editor()
        #expect(await open("web/index.html", in: safari, editor) == nil)
        #expect(browsers.opened.map(\.path) == ["/repo/web/index.html"])
        #expect(browsers.opened.first?.browser == safari)
        #expect(await files.writes == 0)
    }

    @Test func noBrowserMeansTheDefaultOne() async {
        let editor = await editor()
        #expect(await open("a.html", in: nil, editor) == nil)
        #expect(browsers.opened.first?.browser == nil)
    }

    @Test func unsavedEditsAreOnDiskBeforeTheBrowserOpens() async {
        let editor = await editor(["a.html"])
        edit(editor, "a.html", "new")
        var onDiskAtOpen = false
        browsers.onOpen = { onDiskAtOpen = editor.document(for: "a.html")?.hasUnsavedChanges == false }
        #expect(await open("a.html", in: safari, editor) == nil)
        #expect(await files.text("a.html") == "new")
        #expect(onDiskAtOpen)
    }

    @Test func cleanTabIsNotRewritten() async {
        let editor = await editor(["a.html"])
        #expect(await open("a.html", in: safari, editor) == nil)
        #expect(await files.writes == 0)
    }

    @Test func failedSaveDoesNotOpenTheBrowser() async {
        let editor = await editor(["a.html"])
        edit(editor, "a.html", "new")
        await files.failWrites("disk full")
        #expect(await open("a.html", in: safari, editor) == .notSaved("a.html", "disk full"))
        #expect(browsers.opened.isEmpty)
        #expect(editor.document(for: "a.html")?.hasUnsavedChanges == true)
    }

    /// Диск изменён извне при несохранённых правках: сохранение молча выбрало бы «мою» версию.
    @Test func unresolvedDiskConflictDoesNotOpenTheBrowserNorOverwrite() async {
        let editor = await editor(["a.html"])
        edit(editor, "a.html", "mine")
        #expect(await open("a.html", in: safari, editor, isBlocked: true) == .changedOnDisk("a.html"))
        #expect(await files.text("a.html") == "disk")
        #expect(browsers.opened.isEmpty)
    }

    /// Идущее автосохранение — не ошибка: команда ждёт его и открывает файл.
    @Test func waitsForASaveAlreadyRunning() async {
        let editor = await editor(["a.html"])
        edit(editor, "a.html", "new")
        await files.holdWrites()
        let first = Task { await editor.save("a.html") }
        while await files.waitingWrites == 0 { await Task.yield() }
        let opening = Task { await open("a.html", in: safari, editor) }
        for _ in 0..<50 { await Task.yield() }
        #expect(browsers.opened.isEmpty)
        await files.releaseWrites()
        #expect(await first.value)
        #expect(await opening.value == nil)
        #expect(browsers.opened.count == 1)
        #expect(await files.writes == 1)
    }

    /// Конфликт с диском, возникший, пока команда ждала идущую запись, не перезаписывается.
    @Test func conflictRaisedWhileWaitingForASaveIsNotOverwritten() async {
        let editor = await editor(["a.html"])
        edit(editor, "a.html", "one")
        await files.holdWrites()
        let first = Task { await editor.save("a.html") }
        while await files.waitingWrites == 0 { await Task.yield() }
        edit(editor, "a.html", "two")
        var blocked = false
        let opening = Task {
            await OpenInBrowser(browsers: browsers)(
                "a.html", in: nil, root: root, editor: editor, isBlocked: { _ in blocked })
        }
        for _ in 0..<50 { await Task.yield() }
        blocked = true
        await files.releaseWrites()
        _ = await first.value
        #expect(await opening.value == .changedOnDisk("a.html"))
        #expect(await files.writes == 1)
        #expect(browsers.opened.isEmpty)
    }

    @Test func browserFailureIsReported() async {
        let editor = await editor()
        browsers.failure = WebBrowserError(message: "no such app")
        #expect(await open("a.html", in: safari, editor) == .openFailed("a.html", "no such app"))
    }
}
