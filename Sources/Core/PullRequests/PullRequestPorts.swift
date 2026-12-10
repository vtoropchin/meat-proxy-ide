// Порты Core для PR/MR. Реализация — модуль Hosting (клиенты API GitHub/GitLab), сборка — Main.
// Хостинг и токен приходят в каждом вызове (`HostingConnection`), адаптер их не хранит.
// Ошибки — `HostingError` (PR/MR для этих веток уже есть — `.rejected`).

/// Сведения о репозитории на хостинге, нужные PR/MR.
public protocol HostedRepositoryReading: Sendable {
    /// Ветка по умолчанию проекта на хостинге (`main`, `master`…).
    func defaultBranch(on connection: HostingConnection) async throws -> String
}

/// Создание PR/MR.
public protocol PullRequestCreating: Sendable {
    func createPullRequest(_ draft: PullRequestDraft, on connection: HostingConnection) async throws -> PullRequest
}
