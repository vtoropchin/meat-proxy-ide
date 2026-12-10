import Core
import Foundation
@testable import Git

/// Временный репозиторий для интеграционных тестов. Конфигурация пользователя изолирована:
/// глобальный конфиг — свой файл, системный отключён.
struct TestRepository {
    let url: URL
    let environment: GitEnvironment

    init(bare: Bool = false, initialize: Bool = true) throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("meatproxyide-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        // realpath: /var → /private/var, как возвращает git (resolvingSymlinksInPath срезает /private).
        guard let real = realpath(base.path, nil) else { throw SetupError(command: "realpath", output: base.path) }
        let resolved = URL(fileURLWithPath: String(cString: real))
        free(real)
        let config = resolved.appendingPathComponent(".gitconfig-test")
        try """
            [user]
            \tname = Test User
            \temail = test@example.com
            [init]
            \tdefaultBranch = main
            [commit]
            \tgpgsign = false
            [advice]
            \tdetachedHead = false
            """.write(to: config, atomically: true, encoding: .utf8)
        url = resolved.appendingPathComponent(bare ? "remote.git" : "repo")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        environment = .inherited(overrides: [
            "GIT_CONFIG_GLOBAL": config.path, "GIT_CONFIG_NOSYSTEM": "1", "HOME": resolved.path,
        ])
        if initialize {
            try git(bare ? ["init", "-q", "--bare"] : ["init", "-q"])
        }
    }

    var root: RepositoryRoot { RepositoryRoot(path: url.path) }

    var client: GitRepositoryClient { GitRepositoryClient(root: root, environment: environment) }

    var cli: GitCLI { GitCLI(environment: environment) }

    /// Синхронный git для подготовки сценария (не через тестируемый код).
    @discardableResult
    func git(_ arguments: [String], in directory: URL? = nil, stdinFile: URL? = nil) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = arguments
        process.currentDirectoryURL = directory ?? url
        var env = ProcessInfo.processInfo.environment
        env["GIT_CONFIG_GLOBAL"] = url.deletingLastPathComponent().appendingPathComponent(".gitconfig-test").path
        env["GIT_CONFIG_NOSYSTEM"] = "1"
        env["HOME"] = url.deletingLastPathComponent().path
        env["GIT_EDITOR"] = "true"
        process.environment = env
        let out = Pipe()
        if let stdinFile { process.standardInput = try FileHandle(forReadingFrom: stdinFile) }
        process.standardOutput = out
        process.standardError = out
        try process.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let text = String(decoding: data, as: UTF8.self)
        guard process.terminationStatus == 0 else {
            throw SetupError(command: arguments.joined(separator: " "), output: text)
        }
        return text
    }

    func write(_ path: String, _ content: String) throws {
        let file = url.appendingPathComponent(path)
        try FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try content.write(to: file, atomically: true, encoding: .utf8)
    }

    func read(_ path: String) throws -> String {
        try String(contentsOf: url.appendingPathComponent(path), encoding: .utf8)
    }

    func commitAll(_ message: String) throws {
        try git(["add", "-A"])
        try git(["commit", "-q", "-m", message])
    }

    func head() throws -> String {
        try git(["rev-parse", "HEAD"]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    struct SetupError: Error, CustomStringConvertible {
        var command: String
        var output: String
        var description: String { "git \(command): \(output)" }
    }
}
