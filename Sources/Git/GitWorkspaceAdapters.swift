import Core
import Foundation

/// Порты `Workspace` поверх общего адаптера git CLI (`GitCLI`, `GitExecutor`):
/// поиск корня репозитория и клонирование. Окружение, классификация ошибок и
/// неинтерактивный режим git — общие с остальным адаптером.
public struct GitRepositoryLocator: RepositoryLocator {
    public let cli: GitCLI

    public init(cli: GitCLI = GitCLI()) {
        self.cli = cli
    }

    public func repositoryRoot(containing path: String) async throws(RepositoryLookupFailure) -> ProjectLocation? {
        do {
            return ProjectLocation(path: try await cli.repositoryRoot(containing: path).path)
        } catch let error as GitError {
            // Нет папки, не репозиторий, bare/каталог `.git`, нет git или Command Line Tools.
            let message = error.message.lowercased()
            if error.kind == .notARepository || error.kind == .executableNotFound
                || message.contains("must be run in a work tree") || message.contains("xcode-select")
            {
                return nil
            }
            throw RepositoryLookupFailure(message: error.message.isEmpty ? error.description : error.message)
        } catch is CancellationError {
            return nil
        } catch {
            throw RepositoryLookupFailure(message: String(describing: error))
        }
    }
}

public struct GitRepositoryCloner: RepositoryCloner {
    public let cli: GitCLI

    public init(cli: GitCLI = GitCLI()) {
        self.cli = cli
    }

    public func clone(remoteURL: String, into destination: ProjectLocation) async throws(CloneFailure) {
        let target = URL(fileURLWithPath: destination.path)
        let executor = GitExecutor(
            executableURL: cli.executableURL, directory: target.deletingLastPathComponent(),
            environment: cli.environment, credentials: cli.credentials
        )
        do {
            // `--` отделяет адрес от опций: адрес вида `-u...` не станет флагом git.
            try await executor.runNetwork(["clone", "--", remoteURL, target.path], remoteURLs: [remoteURL])
        } catch let error as GitError {
            throw CloneFailure(message: error.message.isEmpty ? error.description : error.message)
        } catch {
            throw CloneFailure(message: String(describing: error))
        }
    }
}

/// `git init` в папке проекта (порт `RepositoryInitializer`).
public struct GitRepositoryInitializer: RepositoryInitializer {
    public let cli: GitCLI

    public init(cli: GitCLI = GitCLI()) {
        self.cli = cli
    }

    public func initializeRepository(at project: ProjectLocation) async throws(RepositoryInitFailure) {
        let executor = GitExecutor(
            executableURL: cli.executableURL, directory: URL(fileURLWithPath: project.path, isDirectory: true),
            environment: cli.environment, credentials: cli.credentials
        )
        do {
            _ = try await executor.run(["init"])
        } catch let error as GitError {
            throw RepositoryInitFailure(message: error.message.isEmpty ? error.description : error.message)
        } catch {
            throw RepositoryInitFailure(message: String(describing: error))
        }
    }
}
