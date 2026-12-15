import Core
import Foundation
import Testing

@testable import FileSystem

@Suite struct DiskFileStatTests {
    private func makeRoot() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("stat-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url.appendingPathComponent("dir"), withIntermediateDirectories: true)
        return url
    }

    @Test func reportsSizeAndModificationOfRegularFile() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("a.php")
        try Data("<?php".utf8).write(to: file)
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: file.path)
        let stat = DiskFileStat(root: RepositoryRoot(path: root.path))
        let fingerprint = await stat.fingerprint(of: "a.php")
        #expect(fingerprint == SourceFingerprint(modified: 1_700_000_000, size: 5))
    }

    @Test func missingFileAndDirectoryHaveNoFingerprint() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let stat = DiskFileStat(root: RepositoryRoot(path: root.path))
        #expect(await stat.fingerprint(of: "missing.php") == nil)
        #expect(await stat.fingerprint(of: "dir") == nil)
    }
}
