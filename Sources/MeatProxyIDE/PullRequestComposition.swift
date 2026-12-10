import Core
import Hosting
import UI

/// Сборка PR/MR (Main): клиенты API хостингов поверх подключения из `HostingComposition`.
/// Список PR/MR переиспользует `pullRequests` (порты `HostedRepositoryReading`, `PullRequestCreating`).
@MainActor
final class PullRequestComposition {
    private let hosting: HostingComposition
    /// Клиенты API GitHub/GitLab; токен приходит в каждом вызове (`HostingConnection`).
    private(set) lazy var pullRequests: HostingPullRequests = {
        let settings = hosting.settings
        return HostingPullRequests(
            transport: URLSessionTransport(pinnedCertificates: { settings.load().pinnedCertificates }))
    }()

    init(hosting: HostingComposition) {
        self.hosting = hosting
    }

    /// Команда «Create Pull Request…» в меню Git.
    var createCommand: Command {
        .createPullRequest { [self] window in makeCreateModel(for: window.context.repository) }
    }

    func makeCreateModel(for repository: Repository) -> CreatePullRequestModel {
        let service = hosting.service
        return CreatePullRequestModel(
            repository: repository, connect: { await service.connection(for: $0) },
            hostedRepository: pullRequests, creator: pullRequests)
    }
}
