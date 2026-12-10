import AppKit
import Core
import Testing

@testable import UI

/// Список файлов проекта из памяти; `calls` — сколько раз его читали.
final class StubFileListing: ProjectFileListing, @unchecked Sendable {
    // Изменяется только из тестов на главном акторе.
    var paths: [RepoPath]
    var calls = 0

    init(_ paths: [RepoPath]) {
        self.paths = paths
    }

    func projectFiles() async throws -> [RepoPath] {
        calls += 1
        return paths
    }
}

final class MemoryRecentFilesStore: RecentFilesStoring, @unchecked Sendable {
    // Изменяется только из тестов на главном акторе.
    var stored: [RepositoryRoot: RecentFiles] = [:]

    func load(for project: RepositoryRoot) -> RecentFiles { stored[project] ?? RecentFiles() }
    func save(_ files: RecentFiles, for project: RepositoryRoot) { stored[project] = files }
}

@MainActor
@Suite(.serialized) struct FileSearchModelTests {
    let root = RepositoryRoot(path: "/tmp/meatproxyide-file-search-test")
    let files: [RepoPath] = [
        "README.md", "Sources/Core/Repository.swift", "Sources/UI/MainWindowController.swift", "docs/commands.md",
    ]

    private func makeModel(recent: [RepoPath] = []) -> (FileSearchModel, MemoryRecentFilesStore) {
        let store = MemoryRecentFilesStore()
        store.stored[root] = RecentFiles(paths: recent)
        return (FileSearchModel(root: root, listing: StubFileListing(files), store: store), store)
    }

    private func type(_ model: FileSearchModel, _ text: String) async {
        for character in text {
            model.query.append(character)
        }
        await model.waitForSearch()
    }

    @Test func typingFiltersProjectFilesWithHighlights() async throws {
        let (model, _) = makeModel()
        await model.reload()
        await type(model, "mwc")
        let first = try #require(model.matches.first)
        #expect(first.path == "Sources/UI/MainWindowController.swift")
        #expect(!first.matchedOffsets.isEmpty)
        #expect(model.totalCount == 1)
        #expect(!model.showsRecentFiles)
    }

    @Test func emptyQueryShowsRecentFilesFirst() async {
        let (model, _) = makeModel(recent: ["docs/commands.md", "README.md"])
        await model.reload()
        #expect(model.showsRecentFiles)
        #expect(model.matches.map(\.path) == ["docs/commands.md", "README.md"])
    }

    @Test func emptyQueryWithoutRecentFilesListsProjectFiles() async {
        let (model, _) = makeModel()
        await model.reload()
        #expect(!model.showsRecentFiles)
        #expect(model.matches.map(\.path) == files)
    }

    @Test func openingRecordsRecentFileAndPersistsIt() async throws {
        let (model, store) = makeModel(recent: ["README.md"])
        await model.reload()
        await type(model, "repo")
        let opened = model.open()
        #expect(opened == "Sources/Core/Repository.swift")
        #expect(store.stored[root]?.paths == ["Sources/Core/Repository.swift", "README.md"])
        #expect(model.recentFiles.first == "Sources/Core/Repository.swift")
    }

    @Test func recentFilesModeFiltersOnlyRecentFiles() async {
        let (model, _) = makeModel(recent: ["docs/commands.md", "README.md"])
        model.mode = .recentFiles
        await model.reload()
        await type(model, "md")
        #expect(Set(model.matches.map(\.path)) == ["docs/commands.md", "README.md"])
        #expect(model.showsRecentFiles)
    }

    @Test func reloadDropsRecentFilesMissingFromProject() async {
        let (model, store) = makeModel(recent: ["gone.swift", "README.md"])
        await model.reload()
        #expect(model.recentFiles == ["README.md"])
        #expect(store.stored[root]?.paths == ["README.md"])
    }

    @Test func selectionMovesWithinResults() async {
        let (model, _) = makeModel()
        await model.reload()
        await type(model, "s")
        let count = model.matches.count
        #expect(count > 1)
        model.moveSelection(by: -1)
        #expect(model.selection == 0)
        model.moveSelection(by: 100)
        #expect(model.selection == count - 1)
        // Новый символ сбрасывает выбор на лучший результат.
        await type(model, "w")
        #expect(model.selection == 0)
    }

    @Test func listingErrorIsReported() async {
        struct Failing: ProjectFileListing {
            struct Failure: Error {}
            func projectFiles() async throws -> [RepoPath] { throw Failure() }
        }
        let model = FileSearchModel(root: root, listing: Failing(), store: MemoryRecentFilesStore())
        await model.reload()
        #expect(model.loadError != nil)
        #expect(model.matches.isEmpty)
    }

    @Test func rowTextSplitsNameAndDirectoryWithHighlights() throws {
        let index = FileSearchIndex(paths: ["Sources/UI/MainWindowController.swift"])
        let match = try #require(index.search("ui/mwc").matches.first)
        let row = FileSearchRowText(match)
        #expect(String(row.name.characters) == "MainWindowController.swift")
        #expect(String(row.directory.characters) == "Sources/UI")
        #expect(FileSearchRowText.highlightedRuns(row.directory) == ["UI"])
        #expect(FileSearchRowText.highlightedRuns(row.name) == ["M", "W", "C"])
    }
}

@MainActor
@Suite(.serialized) struct FileSearchCommandTests {
    private let project = ProjectLocation(path: "/tmp/meatproxyide-file-search-commands")

    private func makeController() -> FileSearchController {
        FileSearchController(listing: { _ in StubFileListing(["README.md"]) }, store: MemoryRecentFilesStore())
    }

    @Test func commandsReplaceStubsWithoutRegistrationIssues() {
        let search = makeController()
        let registry = CommandRegistry.standard.registering(search.commands)
        let catalog = registry.catalog(keymap: .jetBrainsMacOS)
        #expect(catalog.issues.isEmpty)
        let shortcuts = Dictionary(uniqueKeysWithValues: catalog.commands.map { ($0.id, $0.shortcut) })
        #expect(shortcuts[.searchEverywhere] == .doubleTap(.shift))
        #expect(shortcuts[.goToFile] == .stroke("o", [.command, .shift]))
        #expect(shortcuts[.recentFiles] == .stroke("e", [.command]))
    }

    @Test func commandsAreDisabledWithoutProjectWindow() {
        let search = makeController()
        let context = CommandContext(windows: nil, projectWindow: nil)
        for command in search.commands {
            guard case .perform(let isEnabled, _) = command.action else {
                Issue.record("\(command.id) has no action")
                continue
            }
            #expect(!isEnabled(context), "\(command.id)")
        }
    }

    @Test func goToFileShowsPopupAndOpensFileThroughProjectContext() async throws {
        let environment = ProjectWindowEnvironment(panels: .standard, layoutStore: MemoryLayoutStore()) { project in
            Repository(root: RepositoryRoot(path: project.path), git: StubGit())
        }
        let window = MainWindowController(project: project, environment: environment)
        var opened: [RepoPath] = []
        window.context.openFile = { opened.append($0) }
        let search = makeController()
        let command = try #require(search.commands.first { $0.id == .goToFile })
        guard case .perform(let isEnabled, let run) = command.action else {
            Issue.record("no action")
            return
        }
        let context = CommandContext(windows: nil, projectWindow: window)
        #expect(isEnabled(context))
        run(context)
        let model = search.model(for: window)
        #expect(model.mode == .files)
        await model.waitForSearch()
        for _ in 0 ..< 20 where model.matches.isEmpty {
            await Task.yield()
            await model.waitForSearch()
        }
        model.query = "readme"
        await model.waitForSearch()
        let match = try #require(model.matches.first)
        // Как Return в попапе: файл открывается в окне и становится недавним.
        search.popup(for: window).open(match)
        #expect(opened == ["README.md"])
        #expect(model.recentFiles == ["README.md"])
        window.close()
    }

    @Test func commandsTargetTheOpenPopupWhenItHasFocus() throws {
        let environment = ProjectWindowEnvironment(panels: .standard, layoutStore: MemoryLayoutStore()) { project in
            Repository(root: RepositoryRoot(path: project.path), git: StubGit())
        }
        let window = MainWindowController(project: project, environment: environment)
        window.showWindow(nil)
        let search = makeController()
        func action(_ id: CommandID) throws -> (isEnabled: (CommandContext) -> Bool, run: (CommandContext) -> Void) {
            let command = try #require(search.commands.first { $0.id == id })
            guard case .perform(let isEnabled, let run) = command.action else { throw CancellationError() }
            return (isEnabled, run)
        }
        try action(.goToFile).run(CommandContext(windows: nil, projectWindow: window))
        // Ключевое окно — панель попапа: окна проекта в контексте нет.
        let popupFocused = CommandContext(windows: nil, projectWindow: nil)
        #expect(search.popup(for: window).isVisible)
        let recent = try action(.recentFiles)
        #expect(recent.isEnabled(popupFocused))
        recent.run(popupFocused)
        #expect(search.model(for: window).mode == .recentFiles)
        search.popup(for: window).close()
        #expect(!recent.isEnabled(popupFocused))
        window.close()
    }
}
