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

    /// git без пользовательского и системного конфига.
    private var isolatedCLI: GitCLI {
        GitCLI(environment: .inherited(overrides: ["GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_NOSYSTEM": "1"]))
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
        let root = try await GitRepositoryLocator(cli: isolatedCLI).repositoryRoot(
            containing: repo.appendingPathComponent("nested/dir").path
        )
        #expect(root?.path == canonical(repo))
        try? FileManager.default.removeItem(at: sandbox)
    }

    @Test func locatorRejectsPlainFolderAndMissingPath() async throws {
        let plain = sandbox.appendingPathComponent("plain")
        try FileManager.default.createDirectory(at: plain, withIntermediateDirectories: true)
        let locator = GitRepositoryLocator(cli: isolatedCLI)
        #expect(try await locator.repositoryRoot(containing: plain.path) == nil)
        #expect(try await locator.repositoryRoot(containing: sandbox.appendingPathComponent("missing").path) == nil)
        try? FileManager.default.removeItem(at: sandbox)
    }

    @Test func clonerClonesLocalRepository() async throws {
        let origin = try makeRepository(named: "origin")
        let destination = ProjectLocation(path: sandbox.appendingPathComponent("copy").path)
        try await GitRepositoryCloner(cli: isolatedCLI).clone(remoteURL: origin.path, into: destination)
        let root = try await GitRepositoryLocator(cli: isolatedCLI).repositoryRoot(containing: destination.path)
        #expect(root?.path == canonical(URL(fileURLWithPath: destination.path)))
        try? FileManager.default.removeItem(at: sandbox)
    }

    @Test func clonerReportsGitError() async throws {
        let destination = ProjectLocation(path: sandbox.appendingPathComponent("copy").path)
        await #expect(throws: CloneFailure.self) {
            try await GitRepositoryCloner(cli: isolatedCLI).clone(
                remoteURL: sandbox.appendingPathComponent("no-such-repo").path, into: destination
            )
        }
        try? FileManager.default.removeItem(at: sandbox)
    }

    @Test func initializerCreatesRepositoryInPlainFolder() async throws {
        let plain = sandbox.appendingPathComponent("fresh")
        try FileManager.default.createDirectory(at: plain, withIntermediateDirectories: true)
        let project = ProjectLocation(path: canonical(plain))
        try await GitRepositoryInitializer(cli: isolatedCLI).initializeRepository(at: project)
        let root = try await GitRepositoryLocator(cli: isolatedCLI).repositoryRoot(containing: plain.path)
        #expect(root?.path == project.path)
        try? FileManager.default.removeItem(at: sandbox)
    }

    @Test func initializerReportsFailure() async throws {
        let missing = ProjectLocation(path: sandbox.appendingPathComponent("missing").path)
        await #expect(throws: RepositoryInitFailure.self) {
            try await GitRepositoryInitializer(cli: isolatedCLI).initializeRepository(at: missing)
        }
        try? FileManager.default.removeItem(at: sandbox)
    }

    @Test func locatorReportsBrokenRepositoryInsteadOfPlainFolder() async throws {
        let repo = try makeRepository(named: "broken")
        try Data("[core\n".utf8).write(to: repo.appendingPathComponent(".git/config"))
        await #expect(throws: RepositoryLookupFailure.self) {
            _ = try await GitRepositoryLocator(cli: isolatedCLI).repositoryRoot(containing: repo.path)
        }
        try? FileManager.default.removeItem(at: sandbox)
    }
}
