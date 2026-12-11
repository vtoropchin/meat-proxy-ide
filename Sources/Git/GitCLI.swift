import Core
import Foundation

/// Адаптер git CLI: находит репозиторий и создаёт для него клиента (`RepositoryLocating`).
/// Наружный круг: знает про процессы и файловую систему; Core видит только порты.
public struct GitCLI: RepositoryLocating {
    public let executableURL: URL
    public let environment: GitEnvironment
    /// Запасной источник логина/токена для сетевых команд по https (`GIT_ASKPASS`):
    /// клиенты репозиториев и клонирование. `nil` — только окружение пользователя.
    public let credentials: (any RemoteCredentialProviding)?

    public init(
        executableURL: URL = GitCLI.defaultExecutableURL, environment: GitEnvironment = .loginShell(),
        credentials: (any RemoteCredentialProviding)? = nil
    ) {
        self.executableURL = executableURL
        self.environment = environment
        self.credentials = credentials
    }

    /// git из Command Line Tools / Xcode; есть на любой машине разработчика macOS.
    public static let defaultExecutableURL = URL(fileURLWithPath: "/usr/bin/git")

    public func repositoryRoot(containing path: String) async throws -> RepositoryRoot {
        var directory = URL(fileURLWithPath: path)
        var isDirectory: ObjCBool = false
        if FileManager.default.fileExists(atPath: directory.path, isDirectory: &isDirectory), !isDirectory.boolValue {
            directory.deleteLastPathComponent()
        }
        let executor = GitExecutor(executableURL: executableURL, directory: directory, environment: environment)
        let output = try await executor.run(["rev-parse", "--show-toplevel"])
        let root = output.stdout.utf8String.trimmingCharacters(in: .newlines)
        guard !root.isEmpty else {
            throw GitError(kind: .notARepository, arguments: ["rev-parse", "--show-toplevel"], message: path)
        }
        return RepositoryRoot(path: root)
    }

    public func client(for root: RepositoryRoot) -> any GitClient {
        GitRepositoryClient(
            root: root, executableURL: executableURL, environment: environment, credentials: credentials)
    }
}
