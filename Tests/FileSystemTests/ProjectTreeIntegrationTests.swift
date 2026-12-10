@testable import Core
import FileSystem
import Foundation
import Git
import Testing

/// Временный репозиторий для дерева проекта: изолированная конфигурация git.
private struct TreeSandbox {
    let base: URL
    let url: URL
    let environment: GitEnvironment

    init() throws {
        let temporary = FileManager.default.temporaryDirectory
            .appendingPathComponent("meatproxyide-tree-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
        let real = realpath(temporary.path, nil)!
        base = URL(fileURLWithPath: String(cString: real))
        free(real)
        try "[init]\n\tdefaultBranch = main\n".write(
            to: base.appendingPathComponent(".gitconfig-test"), atomically: true, encoding: .utf8)
        url = base.appendingPathComponent("repo")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        environment = .inherited(overrides: [
            "GIT_CONFIG_GLOBAL": base.appendingPathComponent(".gitconfig-test").path,
            "GIT_CONFIG_NOSYSTEM": "1", "HOME": base.path,
        ])
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["init", "-q"]
        process.currentDirectoryURL = url
        try process.run()
        process.waitUntilExit()
    }

    var root: RepositoryRoot { RepositoryRoot(path: url.path) }

    func write(_ relative: String, _ text: String = "") throws {
        let file = url.appendingPathComponent(relative)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: file, atomically: false, encoding: .utf8)
    }

    func remove() { try? FileManager.default.removeItem(at: base) }

    @MainActor
    func makeTree() -> ProjectTree {
        ProjectTree(root: root, listing: DiskDirectoryLister(), ignore: GitRepositoryClient(root: root, environment: environment))
    }
}

@Suite struct DiskDirectoryListerTests {
    @Test func listsFilesDirectoriesAndSymlinkedDirectories() async throws {
        let sandbox = try TreeSandbox()
        defer { sandbox.remove() }
        try sandbox.write("src/main.swift")
        try sandbox.write("README.md")
        try FileManager.default.createSymbolicLink(
            atPath: sandbox.url.appendingPathComponent("link").path, withDestinationPath: "src")
        try FileManager.default.createSymbolicLink(
            atPath: sandbox.url.appendingPathComponent("broken").path, withDestinationPath: "missing")

        let entries = try await DiskDirectoryLister().entries(atPath: sandbox.url.path)
        let byName = Dictionary(uniqueKeysWithValues: entries.map { ($0.name, $0.isDirectory) })
        #expect(byName["src"] == true)
        #expect(byName["README.md"] == false)
        #expect(byName["link"] == true)
        #expect(byName["broken"] == false)
        #expect(byName[".git"] == true)
    }

    @Test func missingDirectoryIsEmpty() async throws {
        #expect(try await DiskDirectoryLister().entries(atPath: "/nonexistent-\(UUID().uuidString)").isEmpty)
    }
}

@MainActor
@Suite struct ProjectTreeIntegrationTests {
    @Test func realRepositoryHidesGitAndMarksIgnored() async throws {
        let sandbox = try TreeSandbox()
        defer { sandbox.remove() }
        try sandbox.write(".gitignore", "build/\n*.log\n")
        try sandbox.write("build/out.o")
        try sandbox.write("app.log")
        try sandbox.write("Sources/main.swift")

        let tree = sandbox.makeTree()
        await tree.load(tree.rootNode)
        let children = try #require(tree.children(of: tree.rootNode))
        #expect(children.map(\.name) == ["build", "Sources", ".gitignore", "app.log"])
        #expect(children.map(\.isIgnored) == [true, false, false, true])
        let build = children[0]
        await tree.load(build)
        #expect(tree.children(of: build)?.map(\.isIgnored) == [true])
    }

    /// Ссылка на каталог рядом с игнорируемым: git отверг бы `link/` («beyond a symbolic
    /// link») вместе со всем запросом, и пометки игнорирования пропали бы.
    @Test func symlinkedDirectoryKeepsIgnoreMarks() async throws {
        let sandbox = try TreeSandbox()
        defer { sandbox.remove() }
        try sandbox.write(".gitignore", "build/\n")
        try sandbox.write("build/out.o")
        try sandbox.write("real/a.txt")
        try FileManager.default.createSymbolicLink(
            atPath: sandbox.url.appendingPathComponent("link").path, withDestinationPath: "real")

        let tree = sandbox.makeTree()
        await tree.load(tree.rootNode)
        let children = try #require(tree.children(of: tree.rootNode))
        #expect(children.map(\.name) == ["build", "link", "real", ".gitignore"])
        #expect(children.map(\.isIgnored) == [true, false, false, false])
        let link = children[1]
        #expect(link.isSymbolicLink && link.isDirectory)
        await tree.load(link)
        #expect(tree.children(of: link)?.map(\.name) == ["a.txt"])
    }

    /// Приёмка: репозиторий на 50k файлов открывается без задержек — дерево читает только
    /// корень, раскрытие каталога читает только его. Генерация 50k файлов долгая, поэтому
    /// тест включается переменной `MEATPROXYIDE_TREE_50K=1`.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["MEATPROXYIDE_TREE_50K"] == "1"))
    func fiftyThousandFilesOpenInstantly() async throws {
        let sandbox = try TreeSandbox()
        defer { sandbox.remove() }
        let manager = FileManager.default
        for directory in 0 ..< 100 {
            let path = sandbox.url.appendingPathComponent("module\(directory)/src")
            try manager.createDirectory(at: path, withIntermediateDirectories: true)
            for file in 0 ..< 500 {
                manager.createFile(atPath: path.appendingPathComponent("File\(file).swift").path, contents: nil)
            }
        }
        let clock = ContinuousClock()
        let tree = sandbox.makeTree()
        let open = await clock.measure { await tree.load(tree.rootNode) }
        let module = try #require(tree.children(of: tree.rootNode)?.first)
        await tree.load(module)
        let src = try #require(tree.children(of: module)?.first)
        let expand = await clock.measure { await tree.load(src) }
        print("50k: open root \(open), expand 500-file directory \(expand)")
        #expect(tree.children(of: tree.rootNode)?.count == 100)
        #expect(tree.children(of: src)?.count == 500)
        #expect(open < .milliseconds(500))
        #expect(expand < .milliseconds(500))
    }
}
