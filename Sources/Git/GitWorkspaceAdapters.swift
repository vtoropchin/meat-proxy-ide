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

    public func repositoryRoot(containing path: String) async -> ProjectLocation? {
        // Не репозиторий, нет папки, нет git — для Workspace всё это «не проект».
        guard let root = try? await cli.repositoryRoot(containing: path) else { return nil }
        return ProjectLocation(path: root.path)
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
