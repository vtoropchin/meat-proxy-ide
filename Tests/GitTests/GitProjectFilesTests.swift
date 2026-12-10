import Core
import Foundation
import Testing

@testable import Git

@Suite("Project files for file search")
struct GitProjectFilesTests {
    @Test("Lists tracked and untracked files, skips ignored and deleted ones, sorted and without duplicates")
    func listsProjectFiles() async throws {
        let repo = try TestRepository()
        try repo.write(".gitignore", "build/\n*.log\n")
        try repo.write("Sources/App.swift", "app")
        try repo.write("README.md", "readme")
        try repo.write("deleted.txt", "x")
        try repo.commitAll("initial")
        try FileManager.default.removeItem(at: repo.url.appendingPathComponent("deleted.txt"))
        try repo.write("Sources/New File.swift", "untracked")
        try repo.write("заметки.md", "unicode")
        try repo.write("build/out.o", "ignored")
        try repo.write("debug.log", "ignored")
        try repo.write("README.md", "modified")

        let files = try await repo.client.projectFiles()

        #expect(files.map(\.rawValue) == [
            ".gitignore", "README.md", "Sources/App.swift", "Sources/New File.swift", "заметки.md",
        ])
    }

    @Test("A conflicted file is listed once")
    func conflictedFileOnce() async throws {
        let repo = try TestRepository()
        try repo.write("a.txt", "base\n")
        try repo.commitAll("base")
        try repo.git(["checkout", "-q", "-b", "other"])
        try repo.write("a.txt", "other\n")
        try repo.commitAll("other")
        try repo.git(["checkout", "-q", "main"])
        try repo.write("a.txt", "main\n")
        try repo.commitAll("main")
        _ = try? repo.git(["merge", "-q", "other"])

        let files = try await repo.client.projectFiles()

        #expect(files == ["a.txt"])
    }

    @Test("Submodules and untracked nested repositories are not listed as files")
    func skipsSubmodulesAndNestedRepositories() async throws {
        let repo = try TestRepository()
        try repo.write("a.txt", "a")
        let nested = repo.url.appendingPathComponent("nested")
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        try repo.git(["init", "-q"], in: nested)
        try "x".write(to: nested.appendingPathComponent("x.txt"), atomically: true, encoding: .utf8)
        try repo.git(["add", "x.txt"], in: nested)
        try repo.git(["commit", "-qm", "x"], in: nested)
        let module = repo.url.appendingPathComponent("vendor/lib")
        try FileManager.default.createDirectory(at: module, withIntermediateDirectories: true)
        try repo.git(["init", "-q"], in: module)
        try "y".write(to: module.appendingPathComponent("y.txt"), atomically: true, encoding: .utf8)
        try repo.git(["add", "y.txt"], in: module)
        try repo.git(["commit", "-qm", "y"], in: module)
        // Gitlink в индексе (как у подмодуля) без .gitmodules.
        try repo.git(["add", "a.txt", "vendor/lib"])
        try repo.git(["commit", "-qm", "base"])

        let files = try await repo.client.projectFiles()

        #expect(files == ["a.txt"])
    }
}
