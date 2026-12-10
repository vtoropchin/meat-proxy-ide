import AppKit
import Core
import SwiftUI
import Testing
@testable import UI

/// Поиск, который сразу отдаёт заданные совпадения и запоминает запросы.
private final class InstantSearcher: TextSearching, @unchecked Sendable {
    let matches: [TextSearchMatch]
    private(set) var queries: [TextSearchQuery] = []

    init(_ matches: [TextSearchMatch]) {
        self.matches = matches
    }

    func search(_ query: TextSearchQuery) -> AsyncThrowingStream<[TextSearchMatch], any Error> {
        queries.append(query)
        let matches = matches
        return AsyncThrowingStream { continuation in
            continuation.yield(matches)
            continuation.finish()
        }
    }
}

private let sample = [
    TextSearchMatch(path: "Sources/A.swift", line: 3, lineText: "    let foo = foo", ranges: [8..<11, 14..<17]),
    TextSearchMatch(path: "Sources/A.swift", line: 9, lineText: "foo()", ranges: [0..<3]),
    TextSearchMatch(path: "README.md", line: 1, lineText: "about foo", ranges: [6..<9]),
]

@MainActor
@Suite(.serialized) struct FindInFilesPanelTests {
    private func settle(_ condition: () -> Bool) async {
        for _ in 0..<500 where !condition() { await Task.yield() }
    }

    @Test func rowsGroupMatchesUnderFilesAndTargetPositions() async {
        let model = FindInFilesModel(searcher: InstantSearcher(sample), publishInterval: .zero)
        model.query.pattern = "foo"
        model.search()
        await settle { model.state == .finished }

        let rows = FindResultRow.rows(model.files)
        #expect(rows.map(\.id) == [
            .file("Sources/A.swift"), .match("Sources/A.swift", index: 0), .match("Sources/A.swift", index: 1),
            .file("README.md"), .match("README.md", index: 0),
        ])
        #expect(FindResultRow.target(.match("Sources/A.swift", index: 1), in: model.files)?.position
            == TextPosition(line: 9, column: 1))
        // Заголовок файла ведёт на первое совпадение.
        let file = FindResultRow.target(.file("Sources/A.swift"), in: model.files)
        #expect(file?.path == "Sources/A.swift")
        #expect(file?.position == TextPosition(line: 3, column: 9))
        #expect(FindResultRow.target(.match("README.md", index: 5), in: model.files) == nil)
        #expect(FindStatusText.make(model) == "3 matches in 2 files")
    }

    @Test func previewHighlightsEveryMatch() {
        let text = FindPreview.attributed(sample[0])
        let highlighted = text.runs.filter { $0.backgroundColor != nil }.map { String(text[$0.range].characters) }
        #expect(highlighted == ["foo", "foo"])
        #expect(String(text.characters) == "let foo = foo")
    }

    @Test func statusShowsErrorAndTruncation() async {
        let failing = FindInFilesModel(searcher: FailingSearcher(), publishInterval: .zero)
        failing.query.pattern = "("
        failing.search()
        await settle { failing.state != .searching }
        #expect(FindStatusText.make(failing) == "bad regex")

        let limited = FindInFilesModel(searcher: InstantSearcher(sample), matchLimit: 2, publishInterval: .zero)
        limited.query.pattern = "foo"
        limited.search()
        await settle { limited.state != .searching }
        #expect(FindStatusText.make(limited) == "2 matches in 1 file (first 2 shown)")
    }

    /// Смоук без взаимодействия: окно проекта с настоящей панелью, ⌘⇧F показывает её и
    /// ставит фокус в поле запроса; запрос из поля доходит до поиска.
    @Test func findCommandShowsPanelAndFocusesQueryField() async throws {
        let searcher = InstantSearcher(sample)
        let panels = PanelRegistry.standard.registering([.findPanel { _ in searcher }])
        let environment = ProjectWindowEnvironment(panels: panels, layoutStore: MemoryLayoutStore()) { project in
            Repository(root: RepositoryRoot(path: project.path), git: StubGit())
        }
        let window = MainWindowController(
            project: ProjectLocation(path: "/tmp/meatproxyide-find-test"), environment: environment)
        window.window?.setFrameAutosaveName("")
        window.window?.setContentSize(NSSize(width: 1200, height: 800))
        window.window?.layoutIfNeeded()

        let registry = CommandRegistry.standard.registering([Command.findInFilesCommand])
        #expect(registry.catalog(keymap: .jetBrainsMacOS).issues.isEmpty)
        let controller = CommandController(registry: registry, keymap: .jetBrainsMacOS) {
            CommandContext(windows: nil, projectWindow: window)
        }
        #expect(controller.perform(.findInFiles))
        #expect(window.context.layout.isShowing(.find))

        var field: NSSearchField?
        for _ in 0..<50 where field == nil {
            await Task.yield()
            window.window?.layoutIfNeeded()
            field = window.window?.contentView.flatMap { FindQueryField.find(in: $0) }
        }
        let query = try #require(field)
        await settle { window.window?.firstResponder === query.currentEditor() }
        #expect(window.window?.firstResponder === query.currentEditor())

        // Ввод в поле и Enter запускают поиск без задержки.
        query.stringValue = "foo"
        let editor = try #require(query.currentEditor() as? NSTextView)
        _ = query.delegate?.control?(query, textView: editor, doCommandBy: #selector(NSResponder.insertNewline(_:)))
        await settle { !searcher.queries.isEmpty }
        #expect(searcher.queries.first?.pattern == "foo")
        window.close()
    }
}

private struct FailingSearcher: TextSearching {
    func search(_ query: TextSearchQuery) -> AsyncThrowingStream<[TextSearchMatch], any Error> {
        AsyncThrowingStream { $0.finish(throwing: TextSearchError(message: "bad regex")) }
    }
}
