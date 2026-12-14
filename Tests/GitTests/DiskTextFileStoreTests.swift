import Core
import Foundation
import Git
import Testing

@Suite struct DiskTextFileStoreTests {
    let directory: URL
    let store: DiskTextFileStore

    init() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("meatproxyide-files-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        directory = base
        store = DiskTextFileStore(root: RepositoryRoot(path: base.path))
    }

    private func make(_ name: String, _ text: String) throws -> URL {
        let url = directory.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
        return url
    }

    @Test func readsContentAndRespectsLimit() async throws {
        _ = try make("src/a.txt", "hello")
        #expect(try await store.read("src/a.txt", maxBytes: 100) == .content(Array("hello".utf8)))
        #expect(try await store.read("src/a.txt", maxBytes: 3) == .tooLarge(size: 5))
    }

    @Test func missingFileAndDirectoryAreErrors() async throws {
        _ = try make("dir/x", "x")
        await #expect(throws: EditorFileError.self) { try await store.read("nope", maxBytes: 10) }
        do {
            _ = try await store.read("dir", maxBytes: 10)
            Issue.record("expected error")
        } catch {
            #expect(error.kind == .isDirectory)
        }
        do {
            _ = try await store.read("nope", maxBytes: 10)
        } catch {
            #expect(error.kind == .notFound)
        }
    }

    @Test func resourceFollowsLinksOnlyInsideTheTreeAndChecksTheTargetSize() async throws {
        let manager = FileManager.default
        _ = try make("img/real.png", "12345")
        let outside = manager.temporaryDirectory.appendingPathComponent("mpide-outside-\(UUID().uuidString)")
        try Data("secret".utf8).write(to: outside)
        defer { try? manager.removeItem(at: outside) }
        try manager.createSymbolicLink(
            at: directory.appendingPathComponent("inside.png"),
            withDestinationURL: directory.appendingPathComponent("img/real.png"))
        try manager.createSymbolicLink(at: directory.appendingPathComponent("escape.png"), withDestinationURL: outside)

        #expect(try await store.readResource("inside.png", maxBytes: 100) == .content(Array("12345".utf8)))
        #expect(try await store.readResource("inside.png", maxBytes: 3) == .tooLarge(size: 5))
        await #expect(throws: EditorFileError.self) { try await store.readResource("escape.png", maxBytes: 100) }
        await #expect(throws: EditorFileError.self) { try await store.readResource("img", maxBytes: 100) }
    }

    @Test func pathOutsideRootIsRejected() async {
        do {
            _ = try await store.read("../outside", maxBytes: 10)
            Issue.record("expected error")
        } catch {
            #expect(error.kind == .other)
        }
    }

    @Test func writeReplacesContentAndKeepsPermissions() async throws {
        let url = try make("run.sh", "#!/bin/sh\n")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        try await store.write(Array("#!/bin/sh\necho hi\n".utf8), to: "run.sh")
        #expect(try String(contentsOf: url, encoding: .utf8) == "#!/bin/sh\necho hi\n")
        let permissions = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
        #expect(permissions == 0o755)
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: directory.path).filter { $0.contains("mpide-") }
        #expect(leftovers.isEmpty)
    }

    @Test func writeThroughSymlinkKeepsLink() async throws {
        let target = try make("real.txt", "a")
        let link = directory.appendingPathComponent("link.txt")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        try await store.write(Array("b".utf8), to: "link.txt")
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: link.path).hasSuffix("real.txt"))
        #expect(try String(contentsOf: target, encoding: .utf8) == "b")
    }

    @Test func writeCreatesNewFile() async throws {
        try await store.write(Array("new".utf8), to: "fresh.txt")
        #expect(try String(contentsOf: directory.appendingPathComponent("fresh.txt"), encoding: .utf8) == "new")
    }
}
