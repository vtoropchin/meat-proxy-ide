import Core
import FileSystem
import Foundation
import Testing

/// Адаптеры папки без git: список файлов, поиск текста, поиск папки.
@Suite struct DiskFolderModeTests {
    private func withFolder<T>(_ files: [String: String], _ body: (URL) async throws -> T) async throws -> T {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("meatproxy-folder-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        for (path, text) in files {
            let url = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        return try await body(root)
    }

    private func search(_ root: URL, _ query: TextSearchQuery) async throws -> [TextSearchMatch] {
        var found: [TextSearchMatch] = []
        for try await batch in DiskTextSearcher(root: RepositoryRoot(path: root.path)).search(query) {
            found += batch
        }
        return found
    }

    @Test func listingSkipsMetadataAndKeepsGitignoredFiles() async throws {
        let files = [
            "a.txt": "a", "src/b.swift": "b", ".env": "x", ".gitignore": "ignored.txt", "ignored.txt": "i",
            ".git/config": "c", ".hg/store": "c", "nested/.svn/entries": "c", ".DS_Store": "d", "src/.DS_Store": "d",
        ]
        let paths = try await withFolder(files) { root in
            try await DiskProjectFileListing(root: RepositoryRoot(path: root.path)).projectFiles()
        }
        #expect(paths.map(\.rawValue) == [".env", ".gitignore", "a.txt", "ignored.txt", "src/b.swift"])
    }

    @Test func listingDoesNotFollowDirectoryLinksButListsFileLinks() async throws {
        let paths = try await withFolder(["real/inner.txt": "i", "top.txt": "t"]) { root in
            let manager = FileManager.default
            try manager.createSymbolicLink(
                atPath: root.appendingPathComponent("loop").path, withDestinationPath: root.path)
            try manager.createSymbolicLink(
                atPath: root.appendingPathComponent("alias.txt").path,
                withDestinationPath: root.appendingPathComponent("top.txt").path)
            try manager.createSymbolicLink(
                atPath: root.appendingPathComponent("broken").path,
                withDestinationPath: root.appendingPathComponent("nowhere").path)
            return try await DiskProjectFileListing(root: RepositoryRoot(path: root.path)).projectFiles()
        }
        #expect(paths.map(\.rawValue) == ["alias.txt", "real/inner.txt", "top.txt"])
    }

    @Test func listingStopsAtLimitKeepingUpperLevels() async throws {
        let files = ["z.txt": "z", "a/1.txt": "1", "a/2.txt": "2", "a/3.txt": "3"]
        let paths = try await withFolder(files) { root in
            try await DiskProjectFileListing(root: RepositoryRoot(path: root.path), limit: 2).projectFiles()
        }
        #expect(paths.map(\.rawValue) == ["a/1.txt", "z.txt"])
    }

    @Test func listingOfMissingFolderThrows() async {
        await #expect(throws: (any Error).self) {
            _ = try await DiskProjectFileListing(root: RepositoryRoot(path: "/nonexistent-\(UUID().uuidString)"))
                .projectFiles()
        }
    }

    @Test func searchFindsLinesCaseInsensitivelyByDefault() async throws {
        let matches = try await withFolder(["a.txt": "first\nHello World\nnone\nhello again\n"]) { root in
            try await search(root, TextSearchQuery(pattern: "hello"))
        }
        #expect(matches.map(\.line) == [2, 4])
        #expect(matches.map(\.path.rawValue) == ["a.txt", "a.txt"])
    }

    @Test func searchHonoursCaseWholeWordAndLiteralText() async throws {
        let files = ["a.txt": "Hello\nhello\nhellos\na.b\naxb\n"]
        try await withFolder(files) { root in
            let exact = try await search(root, TextSearchQuery(pattern: "Hello", isCaseSensitive: true))
            #expect(exact.map(\.line) == [1])
            let word = try await search(root, TextSearchQuery(pattern: "hello", isWholeWord: true))
            #expect(word.map(\.line) == [1, 2])
            let literal = try await search(root, TextSearchQuery(pattern: "a.b"))
            #expect(literal.map(\.line) == [4])
            let regex = try await search(root, TextSearchQuery(pattern: "a.b", isRegex: true))
            #expect(regex.map(\.line) == [4, 5])
        }
    }

    @Test func searchAppliesFileMask() async throws {
        let files = ["a.swift": "needle", "a.txt": "needle", "Tests/b.swift": "needle", "src/c.swift": "needle"]
        try await withFolder(files) { root in
            let swift = try await search(root, TextSearchQuery(pattern: "needle", fileMask: FileMask("*.swift, !Tests")))
            #expect(swift.map(\.path.rawValue) == ["a.swift", "src/c.swift"])
            let scoped = try await search(root, TextSearchQuery(pattern: "needle", fileMask: FileMask("src/*.swift")))
            #expect(scoped.map(\.path.rawValue) == ["src/c.swift"])
            let directory = try await search(root, TextSearchQuery(pattern: "needle", fileMask: FileMask("src/")))
            #expect(directory.map(\.path.rawValue) == ["src/c.swift"])
        }
    }

    @Test func searchSkipsBinaryFilesAndMetadata() async throws {
        let files = ["bin.dat": "needle\u{0}tail", ".git/config": "needle", "ok.txt": "needle\r\n"]
        let matches = try await withFolder(files) { root in
            try await search(root, TextSearchQuery(pattern: "needle"))
        }
        #expect(matches.map(\.path.rawValue) == ["ok.txt"])
        #expect(matches.first?.preview == "needle")
    }

    @Test func invalidRegexFailsWithSearchError() async throws {
        try await withFolder(["a.txt": "a"]) { root in
            _ = await #expect(throws: TextSearchError.self) {
                _ = try await search(root, TextSearchQuery(pattern: "(", isRegex: true))
            }
        }
    }

    @Test func locatorResolvesFolderAndRejectsFilesAndMissingPaths() async throws {
        try await withFolder(["dir/file.txt": "f"]) { root in
            let locator = DiskFolderLocator()
            let folder = root.appendingPathComponent("dir")
            let real = realpath(folder.path, nil).map { pointer -> String in
                defer { free(pointer) }
                return String(cString: pointer)
            }
            #expect(await locator.folder(at: folder.path)?.path == real)
            let link = root.appendingPathComponent("link")
            try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: folder.path)
            #expect(await locator.folder(at: link.path)?.path == real)
            #expect(await locator.folder(at: folder.appendingPathComponent("file.txt").path) == nil)
            #expect(await locator.folder(at: root.appendingPathComponent("missing").path) == nil)
        }
    }
}
