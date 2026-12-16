import Core
import FileSystem
import Foundation
import Synchronization
import Testing

/// Адаптер файловых операций на временной папке. Корзина подменена: тесты её не трогают.
@Suite struct DiskFileOperationsTests {
    private final class Sandbox {
        let root: URL
        let manager = FileManager.default

        init() throws {
            root = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
                .appendingPathComponent("mpide-fileops-\(UUID().uuidString)", isDirectory: true)
            try manager.createDirectory(at: root, withIntermediateDirectories: true)
        }

        deinit { try? manager.removeItem(at: root) }

        func path(_ relative: String) -> String { root.appendingPathComponent(relative).path }

        func write(_ relative: String, _ text: String) throws {
            let url = root.appendingPathComponent(relative)
            try manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }

        func read(_ relative: String) -> String? {
            try? String(contentsOfFile: path(relative), encoding: .utf8)
        }

        func link(_ relative: String, to target: String) throws {
            try manager.createSymbolicLink(atPath: path(relative), withDestinationPath: target)
        }

        func names(_ relative: String = "") throws -> [String] {
            try manager.contentsOfDirectory(atPath: relative.isEmpty ? root.path : path(relative)).sorted()
        }
    }

    private let files = DiskFileOperations(trash: { _ in Issue.record("trash is not expected") })

    @Test func kindDoesNotFollowLinks() async throws {
        let box = try Sandbox()
        try box.write("a.txt", "a")
        try box.write("dir/x", "x")
        try box.link("to-dir", to: "dir")
        try box.link("dangling", to: "nowhere")
        #expect(await files.kind(atPath: box.path("a.txt")) == .file)
        #expect(await files.kind(atPath: box.path("dir")) == .directory)
        #expect(await files.kind(atPath: box.path("to-dir")) == .symbolicLink)
        #expect(await files.kind(atPath: box.path("dangling")) == .symbolicLink)
        #expect(await files.kind(atPath: box.path("missing")) == nil)
    }

    @Test func canonicalPathResolvesLinksToDirectories() async throws {
        let box = try Sandbox()
        try box.write("real/x", "x")
        try box.link("alias", to: "real")
        let real = await files.canonicalPath(ofDirectory: box.path("real"))
        #expect(real?.hasSuffix("/real") == true)
        #expect(await files.canonicalPath(ofDirectory: box.path("alias")) == real)
        #expect(await files.canonicalPath(ofDirectory: box.path("real/x")) == nil)
        #expect(await files.canonicalPath(ofDirectory: box.path("missing")) == nil)
    }

    @Test func canonicalPathKeepsTheCaseOfTheDisk() async throws {
        let box = try Sandbox()
        try box.write("Source/x", "x")
        guard let upper = await files.canonicalPath(ofDirectory: box.path("SOURCE")) else {
            return  // том различает регистр
        }
        #expect(upper.hasSuffix("/Source"))
    }

    @Test func copiesADirectoryWithItsContents() async throws {
        let box = try Sandbox()
        try box.write("src/a/b.txt", "b")
        try await files.copyItem(atPath: box.path("src"), toPath: box.path("copy"))
        #expect(box.read("copy/a/b.txt") == "b")
        #expect(box.read("src/a/b.txt") == "b")
    }

    @Test func copiesALinkAsALink() async throws {
        let box = try Sandbox()
        try box.write("target.txt", "t")
        try box.link("link", to: "target.txt")
        try await files.copyItem(atPath: box.path("link"), toPath: box.path("link copy"))
        #expect(try box.manager.destinationOfSymbolicLink(atPath: box.path("link copy")) == "target.txt")
    }

    @Test func copyNeverOverwrites() async throws {
        let box = try Sandbox()
        try box.write("a.txt", "a")
        try box.write("b.txt", "b")
        await #expect(throws: FileOperationError.self) {
            try await files.copyItem(atPath: box.path("a.txt"), toPath: box.path("b.txt"))
        }
        #expect(box.read("b.txt") == "b")
    }

    @Test func movesAFileIntoAnotherDirectory() async throws {
        let box = try Sandbox()
        try box.write("a.txt", "a")
        try box.write("dir/keep", "")
        try await files.moveItem(atPath: box.path("a.txt"), toPath: box.path("dir/a.txt"))
        #expect(box.read("dir/a.txt") == "a")
        #expect(try box.names() == ["dir"])
    }

    @Test func moveNeverOverwrites() async throws {
        let box = try Sandbox()
        try box.write("a.txt", "a")
        try box.write("b.txt", "b")
        await #expect(throws: FileOperationError.self) {
            try await files.moveItem(atPath: box.path("a.txt"), toPath: box.path("b.txt"))
        }
        #expect(box.read("a.txt") == "a")
        #expect(box.read("b.txt") == "b")
    }

    @Test func moveDoesNotReplaceAnEmptyDirectory() async throws {
        let box = try Sandbox()
        try box.write("src/x", "x")
        try box.manager.createDirectory(atPath: box.path("empty"), withIntermediateDirectories: false)
        await #expect(throws: FileOperationError.self) {
            try await files.moveItem(atPath: box.path("src"), toPath: box.path("empty"))
        }
        #expect(box.read("src/x") == "x")
    }

    @Test func movesALinkItself() async throws {
        let box = try Sandbox()
        try box.write("target/x", "x")
        try box.link("link", to: "target")
        try await files.moveItem(atPath: box.path("link"), toPath: box.path("renamed"))
        #expect(await files.kind(atPath: box.path("renamed")) == .symbolicLink)
        #expect(box.read("target/x") == "x")
    }

    @Test func renamesOnlyTheCaseOfAName() async throws {
        let box = try Sandbox()
        try box.write("readme.md", "r")
        try await files.moveItem(atPath: box.path("readme.md"), toPath: box.path("README.md"))
        #expect(try box.names() == ["README.md"])
        #expect(box.read("README.md") == "r")
    }

    @Test func sameItemIsDecidedByTheFileNotTheSpelling() async throws {
        let box = try Sandbox()
        try box.write("a.txt", "a")
        try box.write("b.txt", "a")
        #expect(await files.isSameItem(atPath: box.path("a.txt"), andPath: box.path("a.txt")))
        #expect(!(await files.isSameItem(atPath: box.path("a.txt"), andPath: box.path("b.txt"))))
        #expect(!(await files.isSameItem(atPath: box.path("a.txt"), andPath: box.path("missing"))))
    }

    /// Жёсткие ссылки — один inode под разными именами: переименование в имя соседней ссылки
    /// не «смена регистра».
    @Test func hardLinksWithDifferentNamesAreDifferentItems() async throws {
        let box = try Sandbox()
        try box.write("a.txt", "a")
        try box.manager.linkItem(atPath: box.path("a.txt"), toPath: box.path("b.txt"))
        #expect(!(await files.isSameItem(atPath: box.path("a.txt"), andPath: box.path("b.txt"))))
    }

    @Test func trashGoesThroughTheInjectedOperation() async throws {
        let box = try Sandbox()
        try box.write("a.txt", "a")
        let trashed = Mutex<[String]>([])
        let files = DiskFileOperations(trash: { url in trashed.withLock { $0.append(url.path) } })
        try await files.trashItem(atPath: box.path("a.txt"))
        #expect(trashed.withLock { $0 } == [box.path("a.txt")])
    }

    @Test func aTrashFailureIsReported() async throws {
        let files = DiskFileOperations(trash: { _ in throw CocoaError(.fileWriteNoPermission) })
        await #expect(throws: FileOperationError.self) {
            try await files.trashItem(atPath: "/nonexistent/x")
        }
    }
}
