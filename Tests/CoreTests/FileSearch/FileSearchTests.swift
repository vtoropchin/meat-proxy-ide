import Testing

@testable import Core

@Suite("Fuzzy file search")
struct FileSearchIndexTests {
    let index = FileSearchIndex(paths: [
        "Sources/UI/MainWindow/MainLayoutViewController.swift",
        "Sources/UI/MainWindowController.swift",
        "Sources/Core/Repository/Repository.swift",
        "Sources/Core/FileSearch/FileSearchIndex.swift",
        "Tests/CoreTests/RepositoryTests.swift",
        "README.md",
        "docs/commands.md",
    ])

    private func paths(_ result: FileSearchResult) -> [String] {
        result.matches.map(\.path.rawValue)
    }

    @Test("Subsequence match ignores ASCII case and spaces")
    func subsequenceIgnoresCase() {
        let result = index.search("mwc")
        #expect(paths(result).first == "Sources/UI/MainWindowController.swift")
        #expect(index.search("M W C").matches.first?.path == "Sources/UI/MainWindowController.swift")
    }

    @Test("Non-matching query returns nothing")
    func noMatch() {
        let result = index.search("zzz")
        #expect(result.matches.isEmpty)
        #expect(result.totalCount == 0)
    }

    @Test("A match in the file name ranks above a match only in the directories")
    func nameAboveDirectory() {
        // «repo» есть в имени Repository.swift и RepositoryTests.swift, у остальных — только в каталогах.
        let result = index.search("repo")
        #expect(Set(paths(result).prefix(2)) == [
            "Sources/Core/Repository/Repository.swift", "Tests/CoreTests/RepositoryTests.swift",
        ])
    }

    @Test("Exact file name wins, shorter path breaks ties")
    func exactName() {
        let result = index.search("readme.md")
        #expect(paths(result).first == "README.md")
        let repository = index.search("repository.swift")
        #expect(paths(repository).first == "Sources/Core/Repository/Repository.swift")
    }

    @Test("Query with a slash matches across directories")
    func slashQuery() {
        let result = index.search("ui/mainwin")
        #expect(paths(result).contains("Sources/UI/MainWindowController.swift"))
        #expect(paths(result).contains("Sources/UI/MainWindow/MainLayoutViewController.swift"))
        #expect(!paths(result).contains("README.md"))
    }

    @Test("Word boundaries are preferred for highlighted positions")
    func boundaryPositions() throws {
        let match = try #require(index.search("fsi").matches.first)
        #expect(match.path == "Sources/Core/FileSearch/FileSearchIndex.swift")
        let text = match.path.rawValue
        let highlighted = match.highlightRanges.map { String(text[$0]) }
        #expect(highlighted == ["F", "S", "I"])
        // Все три — в имени файла.
        #expect(match.matchedOffsets.allSatisfy { $0 >= match.fileNameOffset })
    }

    @Test("Consecutive matched characters are merged into one highlight range")
    func highlightRuns() throws {
        let match = try #require(index.search("readme").matches.first)
        #expect(match.highlightRanges.map { String(match.path.rawValue[$0]) } == ["README"])
    }

    @Test("Refining reuses only previous candidates and gives the same result as a full search")
    func refining() {
        let first = index.search("s")
        let refined = index.search("sw", refining: first)
        let full = index.search("sw")
        #expect(refined.matches == full.matches)
        #expect(refined.totalCount == full.totalCount)
        // Запрос не продолжает прежний — полный перебор.
        let other = index.search("cmd", refining: refined)
        #expect(paths(other).first == "docs/commands.md")
    }

    @Test("A result of another index is not used for refining")
    func otherIndexNotRefined() {
        let small = FileSearchIndex(paths: ["a.swift"])
        let previous = small.search("a")
        let result = index.search("ab", refining: previous)
        #expect(result.totalCount == index.search("ab").totalCount)
    }

    @Test("Empty query lists files in index order up to the limit")
    func emptyQuery() {
        let result = index.search("", limit: 2)
        #expect(paths(result) == [
            "Sources/UI/MainWindow/MainLayoutViewController.swift", "Sources/UI/MainWindowController.swift",
        ])
        #expect(result.totalCount == 7)
    }

    @Test("Limit caps matches but not the total count")
    func limit() {
        let result = index.search("s", limit: 3)
        #expect(result.matches.count == 3)
        #expect(result.totalCount > 3)
    }

    @Test("Non-ASCII paths match byte-wise and highlight whole characters")
    func nonASCII() throws {
        let index = FileSearchIndex(paths: ["docs/заметки.md", "docs/notes.md"])
        let match = try #require(index.search("заметки").matches.first)
        #expect(match.path == "docs/заметки.md")
        #expect(match.highlightRanges.map { String(match.path.rawValue[$0]) } == ["заметки"])
    }
}

@Suite("Recent files")
struct RecentFilesTests {
    @Test("Recording moves the file to the front without duplicates")
    func record() {
        var recent = RecentFiles(paths: ["a", "b", "c"])
        recent.record("c")
        #expect(recent.paths == ["c", "a", "b"])
        recent.record("d")
        #expect(recent.paths == ["d", "c", "a", "b"])
    }

    @Test("Capacity drops the oldest files")
    func capacity() {
        var recent = RecentFiles(capacity: 2)
        recent.record("a")
        recent.record("b")
        recent.record("c")
        #expect(recent.paths == ["c", "b"])
    }

    @Test("Init removes duplicates and applies capacity")
    func initNormalizes() {
        let recent = RecentFiles(paths: ["a", "b", "a", "c"], capacity: 2)
        #expect(recent.paths == ["a", "b"])
    }

    @Test("Retain drops files missing from the project")
    func retain() {
        var recent = RecentFiles(paths: ["a", "gone", "b"])
        recent.retain(existing: ["a", "b"])
        #expect(recent.paths == ["a", "b"])
    }
}

final class InMemoryRecentFilesStore: RecentFilesStoring, @unchecked Sendable {
    // Только из одного теста, последовательно.
    var stored: [RepositoryRoot: RecentFiles] = [:]
    var saves = 0

    func load(for project: RepositoryRoot) -> RecentFiles { stored[project] ?? RecentFiles() }
    func save(_ files: RecentFiles, for project: RepositoryRoot) {
        stored[project] = files
        saves += 1
    }
}

@Suite("Recent files tracker")
struct RecentFilesTrackerTests {
    let root = RepositoryRoot(path: "/tmp/project")

    @Test("Loads, records and persists per project")
    func recordPersists() {
        let store = InMemoryRecentFilesStore()
        store.stored[root] = RecentFiles(paths: ["a"])
        let tracker = RecentFilesTracker(root: root, store: store)
        #expect(tracker.paths == ["a"])
        #expect(tracker.record("b"))
        #expect(store.stored[root]?.paths == ["b", "a"])
        // Повтор того же первого файла ничего не меняет и не пишет.
        #expect(!tracker.record("b"))
        #expect(store.saves == 1)
    }

    @Test("Retain drops missing files and saves only on change")
    func retain() {
        let store = InMemoryRecentFilesStore()
        store.stored[root] = RecentFiles(paths: ["gone", "a"])
        let tracker = RecentFilesTracker(root: root, store: store)
        #expect(tracker.retain(existing: ["a", "b"]))
        #expect(store.stored[root]?.paths == ["a"])
        #expect(!tracker.retain(existing: ["a"]))
        #expect(store.saves == 1)
    }
}

@Suite("File search scope")
struct FileSearchScopeTests {
    @Test("Recent files mode always searches recent files")
    func recentMode() {
        #expect(FileSearchScope.choose(recentFilesMode: true, query: "x", hasRecentFiles: false, projectFilesLoaded: true)
            == .recentFiles)
    }

    @Test("Empty query shows recent files, or project files when there are none")
    func emptyQuery() {
        #expect(FileSearchScope.choose(recentFilesMode: false, query: " ", hasRecentFiles: true, projectFilesLoaded: true)
            == .recentFiles)
        #expect(FileSearchScope.choose(recentFilesMode: false, query: "", hasRecentFiles: false, projectFilesLoaded: true)
            == .projectFiles)
        #expect(FileSearchScope.choose(recentFilesMode: false, query: "", hasRecentFiles: false, projectFilesLoaded: false)
            == .recentFiles)
    }

    @Test("A query searches project files")
    func query() {
        #expect(FileSearchScope.choose(recentFilesMode: false, query: "a", hasRecentFiles: true, projectFilesLoaded: false)
            == .projectFiles)
    }
}
