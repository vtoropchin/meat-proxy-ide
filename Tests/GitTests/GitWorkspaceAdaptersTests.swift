import Core
import Foundation
import Git
import Testing

/// Интеграционные тесты на настоящем git, только локальная файловая система.
@Suite struct GitWorkspaceAdaptersTests {
    let sandbox: URL

    init() throws {
        sandbox = FileManager.default.temporaryDirectory
            .appendingPathComponent("meatproxy-welcome-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: sandbox, withIntermediateDirectories: true)
    }

    private func git(_ arguments: String...) throws {
        let process = Process()
        process.executableURL = GitCLI.defaultExecutableURL
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
    }

    private func makeRepository(named name: String) throws -> URL {
        let repo = sandbox.appendingPathComponent(name)
        try FileManager.default.createDirectory(
            at: repo.appendingPathComponent("nested/dir"), withIntermediateDirectories: true
        )
        try git("-C", repo.path, "init", "-q")
        return repo
    }

    /// git отдаёт путь без симлинков (/private/var вместо /var).
    /// `resolvingSymlinksInPath` намеренно оставляет /var, поэтому realpath(3).
    private func canonical(_ url: URL) -> String {
        guard let resolved = realpath(url.path, nil) else { return url.path }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    @Test func locatorFindsRootFromNestedFolder() async throws {
        let repo = try makeRepository(named: "app")
        let root = await GitRepositoryLocator().repositoryRoot(
            containing: repo.appendingPathComponent("nested/dir").path
        )
        #expect(root?.path == canonical(repo))
        try? FileManager.default.removeItem(at: sandbox)
    }

    @Test func locatorRejectsPlainFolderAndMissingPath() async throws {
        let plain = sandbox.appendingPathComponent("plain")
        try FileManager.default.createDirectory(at: plain, withIntermediateDirectories: true)
        let locator = GitRepositoryLocator()
        #expect(await locator.repositoryRoot(containing: plain.path) == nil)
        #expect(await locator.repositoryRoot(containing: sandbox.appendingPathComponent("missing").path) == nil)
        try? FileManager.default.removeItem(at: sandbox)
    }

    @Test func clonerClonesLocalRepository() async throws {
        let origin = try makeRepository(named: "origin")
        let destination = ProjectLocation(path: sandbox.appendingPathComponent("copy").path)
        try await GitRepositoryCloner().clone(remoteURL: origin.path, into: destination)
        let root = await GitRepositoryLocator().repositoryRoot(containing: destination.path)
        #expect(root?.path == canonical(URL(fileURLWithPath: destination.path)))
        try? FileManager.default.removeItem(at: sandbox)
    }

    @Test func clonerReportsGitError() async throws {
        let destination = ProjectLocation(path: sandbox.appendingPathComponent("copy").path)
        await #expect(throws: CloneFailure.self) {
            try await GitRepositoryCloner().clone(
                remoteURL: sandbox.appendingPathComponent("no-such-repo").path, into: destination
            )
        }
        try? FileManager.default.removeItem(at: sandbox)
    }
}
