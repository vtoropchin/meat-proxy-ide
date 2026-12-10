import Core
import Hosting
import UI

/// Сборка PR/MR (Main): клиенты API хостингов поверх подключения из `HostingComposition`.
/// Создание и список PR/MR используют одни `pullRequests` (порты `HostedRepositoryReading`,
/// `PullRequestCreating`, `PullRequestListing`).
@MainActor
final class PullRequestComposition {
    private let hosting: HostingComposition
    private lazy var transport: URLSessionTransport = {
        let settings = hosting.settings
        return URLSessionTransport(pinnedCertificates: { settings.load().pinnedCertificates })
    }()
    /// Клиенты API GitHub/GitLab; токен приходит в каждом вызове (`HostingConnection`).
    private(set) lazy var pullRequests = HostingPullRequests(transport: transport)

    init(hosting: HostingComposition) {
        self.hosting = hosting
    }

    /// Команда «Create Pull Request…» в меню Git.
    var createCommand: Command {
        .createPullRequest { [self] window in makeCreateModel(for: window.context.repository) }
    }

    /// Панель Pull Requests / Merge Requests.
    var listPanel: PanelDescriptor {
        .pullRequestsPanel { [self] context in makeListModel(for: context.repository) }
    }

    func makeCreateModel(for repository: Repository) -> CreatePullRequestModel {
        let service = hosting.service
        return CreatePullRequestModel(
            repository: repository, connect: { await service.connection(for: $0) },
            hostedRepository: pullRequests, creator: pullRequests)
    }

    func makeListModel(for repository: Repository) -> PullRequestListModel {
        let service = hosting.service
        return PullRequestListModel(
            repository: repository, connect: { await service.connection(for: $0) },
            listing: pullRequests, accounts: HostingAPIAccountReader(transport: transport))
    }
}
