import AppKit
import Core
import Synchronization
import SwiftUI
import Testing
@testable import UI

// MARK: - Фейки индекса

/// Файлы, stat и чтение в одном фейке. Строки содержимого: `def <kind> <name> [контейнер]` и
/// `ref <kind> <name>`.
private final class Sources: ProjectFileListing, SourceFileStatting, TextFileAccess, Sendable {
    private let files = Mutex<[RepoPath: String]>([:])
    func set(_ path: RepoPath, _ text: String) { files.withLock { $0[path] = text } }
    func projectFiles() async throws -> [RepoPath] { files.withLock { $0.keys.sorted() } }
    func fingerprint(of path: RepoPath) async -> SourceFingerprint? {
        files.withLock { $0[path].map { SourceFingerprint(modified: 1, size: $0.utf8.count) } }
    }
    func read(_ path: RepoPath, maxBytes: Int) async throws(EditorFileError) -> FileReadResult {
        guard let text = files.withLock({ $0[path] }) else { throw EditorFileError(kind: .notFound, message: "no file") }
        return .content(Array(text.utf8))
    }
    func write(_ bytes: [UInt8], to path: RepoPath) async throws(EditorFileError) {}
}

private struct LineExtractor: SymbolExtracting {
    func supports(_ path: RepoPath) -> Bool { path.rawValue.hasSuffix(".fake") }
    func occurrences(in text: String, path: RepoPath) async -> [SymbolOccurrence] {
        var result: [SymbolOccurrence] = []
        for (index, line) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            let parts = line.split(separator: " ").map(String.init)
            guard parts.count >= 3, parts[0] == "def" || parts[0] == "ref", let kind = SymbolKind(rawValue: parts[1])
            else { continue }
            let column = line.range(of: parts[2]).map { line.distance(from: line.startIndex, to: $0.lowerBound) } ?? 0
            result.append(
                SymbolOccurrence(
                    name: parts[2], kind: kind, role: parts[0] == "def" ? .definition : .reference, path: path,
                    line: index + 1, column: column, container: parts.count > 3 ? parts[3] : nil))
        }
        return result
    }
}

private actor MemoryStore: SymbolIndexStoring, SymbolIndexStoreOpening {
    private var items: [RepoPath: [SymbolOccurrence]] = [:]
    private var prints: [RepoPath: SourceFingerprint] = [:]
    func openStore(for root: RepositoryRoot) async throws -> any SymbolIndexStoring { self }
    func fingerprints() async throws -> [RepoPath: SourceFingerprint] { prints }
    func replace(_ updates: [SymbolFileUpdate]) async throws {
        for update in updates {
            prints[update.path] = update.fingerprint
            items[update.path] = update.occurrences
        }
    }
    func remove(_ paths: [RepoPath]) async throws { for path in paths { items[path] = nil; prints[path] = nil } }
    func removeAll() async throws { items = [:]; prints = [:] }
    private func all(_ role: SymbolRole, _ name: String, _ kinds: Set<SymbolKind>?) -> [SymbolOccurrence] {
        items.values.flatMap { $0 }.filter { $0.role == role && $0.name == name && (kinds?.contains($0.kind) ?? true) }
    }
    func definitions(named name: String, kinds: Set<SymbolKind>?) async throws -> [SymbolOccurrence] {
        all(.definition, name, kinds)
    }
    func references(named name: String, kinds: Set<SymbolKind>?) async throws -> [SymbolOccurrence] {
        all(.reference, name, kinds)
    }
    func searchDefinitions(matching query: String, limit: Int) async throws -> [SymbolOccurrence] {
        Array(all(.definition, query, nil).prefix(limit))
    }
    func occurrences(in path: RepoPath) async throws -> [SymbolOccurrence] { items[path] ?? [] }
    func close() async {}
}

@MainActor
private func makeIndex(_ files: [RepoPath: String]) async -> SymbolIndex {
    let sources = Sources()
    for (path, text) in files { sources.set(path, text) }
    let index = SymbolIndex(
        root: RepositoryRoot(path: "/r"), files: sources, stat: sources, reader: sources, extractor: LineExtractor(),
        store: MemoryStore(), sleep: { _ in })
    index.start()
    await index.settled()
    return index
}

/// Навигация с записью действий вместо окна.
@MainActor
private final class Harness {
    let navigation: SymbolNavigation
    var opened: [SymbolOccurrence] = []
    var panelShown = 0
    var signals = 0
    var requests: [SymbolPopupRequest] = []
    /// Ответ попапа выбора объявления: номер строки; `nil` — закрыт.
    var choice: Int? = 0
    /// Ответ попапа использований.
    var usagesAnswer: SymbolPopupChoice = .showInPanel
    let texts: [RepoPath: String]

    var offered: [[SymbolOccurrence]] {
        requests.filter { $0.mode == .declarations }.map { $0.rows.map(\.occurrence) }
    }

    init(index: SymbolIndex, texts: [RepoPath: String], highlighter: (any SyntaxHighlighting)? = nil) {
        self.texts = texts
        var box: Harness?
        navigation = SymbolNavigation(
            index: index, open: { box?.opened.append($0) }, showUsagesPanel: { box?.panelShown += 1 },
            sourceText: { box?.texts[$0] },
            popup: { request, _ in
                box?.requests.append(request)
                switch request.mode {
                case .declarations:
                    return box?.choice.map { .open(request.rows[$0].occurrence) } ?? .cancelled
                case .usages:
                    return box?.usagesAnswer ?? .cancelled
                }
            },
            highlighter: highlighter,
            signal: { box?.signals += 1 }, sleep: { _ in })
        box = self
    }
}

@MainActor
struct SymbolNavigationTests {
    private static let files: [RepoPath: String] = [
        "a.fake": "def class Foo\nref class Foo\nref class Bar",
        "b.fake": "def class Bar\nref class Foo",
        "c.fake": "def class Bar",
    ]

    private func harness() async -> Harness {
        Harness(index: await makeIndex(Self.files), texts: Self.files)
    }

    @Test func goToDeclarationJumpsToSingleDefinition() async {
        let h = await harness()
        // `ref class Foo` во второй строке a.fake; смещение внутри «Foo».
        let text = Self.files["a.fake"]!
        let offset = (text as NSString).range(of: "Foo", range: NSRange(location: 14, length: 20)).location + 1
        let outcome = await h.navigation.goToDeclaration(in: "a.fake", text: text, utf16Offset: offset)
        #expect(outcome == .jumped(h.opened[0]))
        #expect(h.opened.map(\.path) == ["a.fake"])
        #expect(h.opened.first?.line == 1)
        #expect(h.offered.isEmpty)
    }

    @Test func goToDeclarationOffersChoiceForSeveralDefinitions() async {
        let h = await harness()
        h.choice = 1
        let text = Self.files["a.fake"]!
        let offset = (text as NSString).range(of: "Bar").location + 1
        let outcome = await h.navigation.goToDeclaration(in: "a.fake", text: text, utf16Offset: offset)
        #expect(h.offered.count == 1)
        #expect(h.offered[0].count == 2)
        #expect(outcome == .jumped(h.offered[0][1]))
        #expect(h.opened == [h.offered[0][1]])
    }

    @Test func cancelledChoiceOpensNothing() async {
        let h = await harness()
        h.choice = nil
        let text = Self.files["a.fake"]!
        let offset = (text as NSString).range(of: "Bar").location + 1
        let outcome = await h.navigation.goToDeclaration(in: "a.fake", text: text, utf16Offset: offset)
        #expect(outcome == .cancelled)
        #expect(h.opened.isEmpty)
        #expect(h.signals == 0)
    }

    @Test func goToDeclarationOnDefinitionShowsUsages() async {
        let h = await harness()
        let text = Self.files["a.fake"]!
        let outcome = await h.navigation.goToDeclaration(in: "a.fake", text: text, utf16Offset: 11)
        // Определение Foo (a.fake:1): использования — a.fake:2 и b.fake:2.
        #expect(outcome == .usagesShown(2))
        #expect(h.opened.isEmpty)
        // Сначала попап использований; его кнопка переносит их в панель.
        #expect(h.requests.map(\.mode) == [.usages])
        #expect(h.requests.first?.title == "Class Foo")
        #expect(h.panelShown == 1)
        #expect(h.navigation.usages.groups.map(\.path) == ["a.fake", "b.fake"])
        #expect(h.navigation.usages.groups.first?.rows.first?.preview == "ref class Foo")
    }

    @Test func missingDeclarationSignalsAndSetsMessage() async {
        let h = await harness()
        let text = "ref class Nowhere"
        let outcome = await h.navigation.goToDeclaration(in: "z.fake", text: text, utf16Offset: 12)
        #expect(outcome == .notFound)
        #expect(h.signals == 1)
        #expect(h.navigation.message?.contains("Nowhere") == true)
        #expect(h.opened.isEmpty)
    }

    @Test func noWordAtCursorIsNotFound() async {
        let h = await harness()
        let outcome = await h.navigation.goToDeclaration(in: "a.fake", text: "  ", utf16Offset: 1)
        #expect(outcome == .notFound)
        #expect(h.signals == 1)
    }

    @Test func findUsagesFromReferenceShowsUsagesOfItsDeclaration() async {
        let h = await harness()
        let text = Self.files["b.fake"]!
        let offset = (text as NSString).range(of: "Foo").location + 1
        let outcome = await h.navigation.findUsages(in: "b.fake", text: text, utf16Offset: offset)
        #expect(outcome == .usagesShown(2))
        #expect(h.navigation.usages.definition?.path == "a.fake")
        #expect(h.navigation.usages.count == 2)
        #expect(h.navigation.usages.title == "Usages of Foo — 2")
    }

    @Test func findUsagesWithoutUsagesShowsEmptyResult() async {
        let h = await harness()
        let text = Self.files["c.fake"]!
        // Bar в c.fake — определение; ссылки на Bar есть (a.fake:3), но Foo-пример без ссылок: берём новое имя.
        let outcome = await h.navigation.findUsages(in: "c.fake", text: "def class Lonely", utf16Offset: 12)
        _ = text
        #expect(outcome == .usagesShown(0))
        #expect(h.navigation.usages.groups.isEmpty)
        #expect(h.navigation.usages.state == .results)
    }

    @Test func findUsagesWithSeveralDeclarationsAsksUser() async {
        let h = await harness()
        h.choice = 0
        let text = Self.files["a.fake"]!
        let offset = (text as NSString).range(of: "Bar").location + 1
        _ = await h.navigation.findUsages(in: "a.fake", text: text, utf16Offset: offset)
        #expect(h.offered.count == 1)
        #expect(h.navigation.usages.definition == h.offered[0][0])
    }

    @Test func supersededUsagesSearchDoesNotStaySearching() async {
        let h = await harness()
        let text = Self.files["a.fake"]!
        async let first = h.navigation.findUsages(in: "a.fake", text: text, utf16Offset: 11)
        async let second = h.navigation.goToDeclaration(in: "z.fake", text: "", utf16Offset: 0)
        _ = await (first, second)
        if case .searching = h.navigation.usages.state { Issue.record("stuck in searching") }
    }

    @Test func messageDisappearsAfterDelay() async {
        let h = await harness()
        _ = await h.navigation.goToDeclaration(in: "a.fake", text: "", utf16Offset: 0)
        #expect(h.navigation.message != nil)
        for _ in 0 ..< 50 where h.navigation.message != nil { await Task.yield() }
        #expect(h.navigation.message == nil)
    }
}

@MainActor
struct SymbolSearchTests {
    @Test func searchModelFindsAndMovesSelection() async {
        let index = await makeIndex(["a.fake": "def class Foo\ndef class Foo2"])
        let model = SymbolSearchModel(index: index)
        model.query = "Foo"
        await model.search()
        #expect(!model.matches.isEmpty)
        #expect(model.selected?.symbol.name == "Foo")
        model.moveSelection(by: 5)
        #expect(model.selection == model.matches.count - 1)
        model.moveSelection(by: -50)
        #expect(model.selection == 0)
        model.query = "  "
        await model.search()
        #expect(model.matches.isEmpty)
        #expect(model.selected == nil)
    }

    @Test func nameSegmentsMarkMatchedUnits() {
        let segments = SymbolNameText.segments("FooBar", matched: [0, 3, 4, 99])
        #expect(segments.map(\.text) == ["F", "oo", "Ba", "r"])
        #expect(segments.map(\.isMatch) == [true, false, true, false])
        #expect(SymbolNameText.segments("", matched: [0]).isEmpty)
    }

    @Test func rowTextAndLinePreview() {
        let item = SymbolOccurrence(
            name: "run", kind: .method, role: .definition, path: "src/A.php", line: 7, column: 4, container: "A")
        let text = String(repeating: "\n", count: 6) + "    run();"
        #expect(SymbolLinePreview.preview(of: item, in: text) == SymbolPreviewLine(text: "run();", match: 0 ..< 3))
        // Имя за пределами строки (файл изменился) — без выделения.
        var moved = item
        moved.column = 40
        #expect(SymbolLinePreview.preview(of: moved, in: text)?.match == nil)
        #expect(SymbolLinePreview.line(2, in: "one\n   two  \nthree") == "two")
        #expect(SymbolLinePreview.line(4, in: "one\ntwo") == nil)
        // CRLF: "\r\n" — одна графема, строки всё равно находятся, "\r" срезается.
        #expect(SymbolLinePreview.line(2, in: "one\r\n  two\r\nthree") == "two")
        #expect(SymbolLinePreview.line(3, in: "one\r\ntwo\r\nthree") == "three")
        #expect(SymbolLinePreview.line(0, in: "one") == nil)
    }

    @Test func commandsAndPanel() {
        let ids = Command.symbolNavigationCommands.map(\.id)
        #expect(ids == [.goToDeclaration, .findUsages, .goToSymbol, .rebuildSymbolIndex])
        let shortcuts = Command.symbolNavigationCommands.map(\.spec.defaultShortcut)
        #expect(
            shortcuts == [
                .stroke("b", [.command]), .stroke(.function(7), [.option]), .stroke("o", [.command, .option]), nil,
            ])
        let panel = PanelDescriptor.usagesPanel
        #expect(panel.id == .usages)
        #expect(panel.zone == .bottom)
    }

    @Test func usagesModelGroupsAndClears() {
        let model = UsagesModel()
        let definition = SymbolOccurrence(name: "A", kind: .class, role: .definition, path: "a", line: 1, column: 0)
        let use = SymbolOccurrence(name: "A", kind: .class, role: .reference, path: "b", line: 3, column: 2)
        model.beginSearch(name: "A")
        #expect(model.title == "Searching usages of A…")
        model.show(definition: definition, usages: [use], previews: [use: SymbolPreviewLine(text: "new A()")])
        #expect(model.groups.first?.rows.first?.preview == "new A()")
        model.clear()
        #expect(model.state == .idle)
        #expect(model.count == 0)
    }
}

@MainActor
struct SymbolWiringTests {
    private final class NoLayoutStore: WindowLayoutStore {
        func loadLayout(for project: ProjectLocation) -> WindowLayout? { nil }
        func saveLayout(_ layout: WindowLayout, for project: ProjectLocation) {}
    }

    @Test func contextHasNavigationOnlyWithIndex() async {
        let root = RepositoryRoot(path: "/r")
        let project = ProjectLocation(path: "/r")
        let layout = ProjectLayout(project: project, panels: PanelRegistry.standard.panelIDsByZone, store: NoLayoutStore())
        let git = StubGit()
        let bare = ProjectContext(project: project, repository: Repository(root: root, git: git), layout: layout)
        #expect(bare.symbols == nil)
        #expect(bare.symbolNavigation == nil)
        let index = await makeIndex([:])
        let full = ProjectContext(
            project: project, repository: Repository(root: root, git: git), layout: layout, symbols: index)
        #expect(full.symbolNavigation != nil)
    }

    @Test func commandClickIgnoresPositionsPastLineEnd() {
        #expect(EditorTextView.hitsCharacter(at: 1, in: "foo\nbar"))
        #expect(!EditorTextView.hitsCharacter(at: 3, in: "foo\nbar"))
        #expect(!EditorTextView.hitsCharacter(at: 7, in: "foo\nbar"))
        #expect(!EditorTextView.hitsCharacter(at: -1, in: "foo"))
    }
}

/// Подсветка: каждое слово — `function`, остальное без раскраски.
private struct WordHighlighter: SyntaxHighlighting {
    func highlight(_ text: String, path: RepoPath) async -> [SyntaxSpan] {
        var spans: [SyntaxSpan] = []
        var start: Int?
        for (offset, unit) in text.utf16.enumerated() {
            let isLetter = (unit >= 0x41 && unit <= 0x5A) || (unit >= 0x61 && unit <= 0x7A)
            if isLetter, start == nil { start = offset }
            if !isLetter, let begin = start {
                spans.append(SyntaxSpan(range: begin ..< offset, kind: .function))
                start = nil
            }
        }
        if let begin = start { spans.append(SyntaxSpan(range: begin ..< text.utf16.count, kind: .function)) }
        return spans
    }
}

@MainActor
struct SymbolPopupTests {
    private static let files: [RepoPath: String] = [
        "a.fake": "def class Foo\nref class Foo\nref class Bar",
        "b.fake": "def class Bar\n  ref class Foo",
        "c.fake": "def class Bar",
    ]

    private func harness(highlighter: (any SyntaxHighlighting)? = nil) async -> Harness {
        Harness(index: await makeIndex(Self.files), texts: Self.files, highlighter: highlighter)
    }

    @Test func usagesPopupOpensChosenUsage() async {
        let h = await harness()
        let target = SymbolOccurrence(name: "Foo", kind: .class, role: .reference, path: "b.fake", line: 2, column: 12)
        h.usagesAnswer = .open(target)
        let outcome = await h.navigation.goToDeclaration(in: "a.fake", text: Self.files["a.fake"]!, utf16Offset: 11)
        #expect(outcome == .usagesShown(2))
        #expect(h.opened == [target])
        #expect(h.panelShown == 0)
        #expect(h.navigation.usages.state == .idle)
    }

    @Test func cancelledUsagesPopupLeavesPanelAlone() async {
        let h = await harness()
        h.usagesAnswer = .cancelled
        _ = await h.navigation.goToDeclaration(in: "a.fake", text: Self.files["a.fake"]!, utf16Offset: 11)
        #expect(h.opened.isEmpty)
        #expect(h.panelShown == 0)
    }

    @Test func definitionWithoutUsagesSignalsInsteadOfPopup() async {
        let h = await harness()
        let outcome = await h.navigation.goToDeclaration(in: "z.fake", text: "def class Lonely", utf16Offset: 12)
        #expect(outcome == .usagesShown(0))
        #expect(h.requests.isEmpty)
        #expect(h.signals == 1)
        #expect(h.navigation.message == "No usages of ‘Lonely’ found")
    }

    @Test func popupRowsCarryMatchAndHighlight() async {
        let h = await harness(highlighter: WordHighlighter())
        _ = await h.navigation.goToDeclaration(in: "a.fake", text: Self.files["a.fake"]!, utf16Offset: 11)
        let rows = h.requests.first?.rows ?? []
        #expect(rows.map(\.line.text) == ["ref class Foo", "ref class Foo"])
        // Отступ строки b.fake срезан, имя сдвинуто вместе с ним.
        #expect(rows.map(\.line.match) == [10 ..< 13, 10 ..< 13])
        // Строки одного файла подсвечены одним вызовом и разрезаны обратно по строкам.
        #expect(rows.first?.line.spans.map(\.range) == [0 ..< 3, 4 ..< 9, 10 ..< 13])
    }

    @Test func navigableRangeOnlyForResolvableWords() async {
        let h = await harness()
        let text = Self.files["a.fake"]!
        let foo = (text as NSString).range(of: "Foo", range: NSRange(location: 14, length: 13)).location
        #expect(await h.navigation.navigableRange(in: "a.fake", text: text, utf16Offset: foo + 1) == foo ..< foo + 3)
        // Определение тоже навигация (покажет использования).
        #expect(await h.navigation.navigableRange(in: "a.fake", text: text, utf16Offset: 11) == 10 ..< 13)
        #expect(await h.navigation.navigableRange(in: "a.fake", text: "ref class Nope", utf16Offset: 11) == nil)
        #expect(await h.navigation.navigableRange(in: "a.fake", text: text, utf16Offset: 3) == nil)
    }

    @Test func highlightSplitsAcrossLines() {
        let spans = [
            SyntaxSpan(range: 0 ..< 2, kind: .keyword), SyntaxSpan(range: 1 ..< 6, kind: .string),
            SyntaxSpan(range: 7 ..< 8, kind: .number),
        ]
        let split = SymbolPreviewHighlight.split(spans, lines: ["abc", "def", "g"])
        #expect(split[0] == [SyntaxSpan(range: 0 ..< 2, kind: .keyword), SyntaxSpan(range: 1 ..< 3, kind: .string)])
        // Перевод строки (7) не принадлежит ни одной строке.
        #expect(split[1] == [SyntaxSpan(range: 0 ..< 2, kind: .string)])
        #expect(split[2].isEmpty)
    }

    @Test func codePiecesFollowSpansAndMatch() {
        let line = SymbolPreviewLine(
            text: "new Foo()", match: 4 ..< 7,
            spans: [SyntaxSpan(range: 0 ..< 3, kind: .keyword), SyntaxSpan(range: 4 ..< 7, kind: .type)])
        let pieces = SymbolCodeText.pieces(line)
        #expect(pieces.map(\.text) == ["new", " ", "Foo", "()"])
        #expect(pieces.map(\.kind) == [.keyword, nil, .type, nil])
        #expect(pieces.map(\.isMatch) == [false, false, true, false])
        #expect(SymbolCodeText.pieces(.empty).isEmpty)
    }

    @Test func shortPathAndTitle() {
        #expect(SymbolPathText.short("routes/web.php") == "routes/web.php")
        #expect(SymbolPathText.short("app/Http/routes/web.php") == "…/routes/web.php")
        let method = SymbolOccurrence(
            name: "get", kind: .method, role: .definition, path: "a.php", line: 1, column: 0, container: "Route")
        #expect(SymbolPopupRequest.usagesTitle(of: method) == "Method Route.get")
    }

    @Test func popupModelFiltersAndMoves() {
        func row(_ path: RepoPath, _ text: String) -> UsagesModel.Row {
            UsagesModel.Row(
                occurrence: SymbolOccurrence(name: "x", kind: .function, role: .reference, path: path, line: 1, column: 0),
                line: SymbolPreviewLine(text: text))
        }
        let model = SymbolPopupModel(
            request: SymbolPopupRequest(
                mode: .usages, title: "t", rows: [row("a/web.php", "get()"), row("b/api.php", "post()")], anchor: nil))
        #expect(model.countText == "2 usages")
        model.moveSelection(by: 5)
        #expect(model.selected?.occurrence.path == "b/api.php")
        model.filter = "WEB"
        #expect(model.rows.count == 1)
        #expect(model.selection == 0)
        model.filter = "post"
        #expect(model.selected?.occurrence.path == "b/api.php")
    }

    @Test func rowBackgroundPrefersSelectionOverHover() {
        #expect(SymbolRowBackground.color(selected: true, hovered: true) == Color.theme(.selectionBackground))
        #expect(SymbolRowBackground.color(selected: false, hovered: true) == Color.theme(.hoverBackground))
        #expect(SymbolRowBackground.color(selected: false, hovered: false) == Color.clear)
    }

    @Test func popupFrameStaysOnScreen() {
        let screen = NSRect(x: 0, y: 0, width: 1000, height: 800)
        let size = NSSize(width: 400, height: 300)
        #expect(SymbolPopup.frame(size: size, topLeft: NSPoint(x: 100, y: 500), screen: screen).origin == NSPoint(x: 100, y: 200))
        // У правого края — сдвиг влево; у нижнего — над строкой.
        let corner = SymbolPopup.frame(size: size, topLeft: NSPoint(x: 900, y: 100), screen: screen)
        #expect(corner.origin == NSPoint(x: 600, y: 120))
    }

    @Test func commandHoverUnderlinesAndRestoresColors() {
        let view = EditorTextView(frame: NSRect(x: 0, y: 0, width: 200, height: 100))
        view.string = "let foo = 1"
        let storage = view.textStorage!
        storage.addAttribute(.foregroundColor, value: NSColor.red, range: NSRange(location: 4, length: 3))
        view.showCommandHover(NSRange(location: 4, length: 3))
        #expect(view.commandHoverRange == NSRange(location: 4, length: 3))
        #expect(storage.attribute(.underlineStyle, at: 5, effectiveRange: nil) as? Int == NSUnderlineStyle.single.rawValue)
        view.clearCommandHover()
        #expect(view.commandHoverRange == nil)
        #expect(storage.attribute(.underlineStyle, at: 5, effectiveRange: nil) == nil)
        #expect(storage.attribute(.foregroundColor, at: 5, effectiveRange: nil) as? NSColor == NSColor.red)
        // Выход за конец текста — без подчёркивания.
        view.showCommandHover(NSRange(location: 9, length: 10))
        #expect(view.commandHoverRange == nil)
    }
}
