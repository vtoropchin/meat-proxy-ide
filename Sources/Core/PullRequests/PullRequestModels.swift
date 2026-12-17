import Foundation

/// Pull request (GitHub) или merge request (GitLab) — общая модель Core.
/// Используют создание PR/MR и список PR/MR.
public struct PullRequest: Equatable, Hashable, Sendable, Identifiable {
    public enum State: String, Equatable, Hashable, Sendable {
        case open, closed, merged
    }

    /// Номер в проекте: `number` у GitHub, `iid` у GitLab.
    public var number: Int
    public var title: String
    public var body: String
    /// Ветка с изменениями (head / source_branch).
    public var sourceBranch: String
    /// Ветка, в которую сливается (base / target_branch).
    public var targetBranch: String
    public var isDraft: Bool
    public var state: State
    /// Страница PR/MR в веб-интерфейсе хостинга.
    public var webURL: String

    public init(
        number: Int, title: String, body: String = "", sourceBranch: String, targetBranch: String,
        isDraft: Bool = false, state: State = .open, webURL: String
    ) {
        self.number = number
        self.title = title
        self.body = body
        self.sourceBranch = sourceBranch
        self.targetBranch = targetBranch
        self.isDraft = isDraft
        self.state = state
        self.webURL = webURL
    }

    public var id: Int { number }
}

/// Что создать: ветки и текст. Источник и цель — ветки одного репозитория на хостинге
/// (PR из форка в MVP не поддерживается).
public struct PullRequestDraft: Equatable, Sendable {
    public var sourceBranch: String
    public var targetBranch: String
    public var title: String
    public var body: String
    /// Черновик: GitHub — `draft`, GitLab — префикс `Draft:` в заголовке.
    public var isDraft: Bool

    public init(sourceBranch: String, targetBranch: String, title: String, body: String = "", isDraft: Bool = false) {
        self.sourceBranch = sourceBranch
        self.targetBranch = targetBranch
        self.title = title
        self.body = body
        self.isDraft = isDraft
    }
}

extension HostingKind {
    /// «Pull Request» или «Merge Request».
    public var pullRequestName: String {
        switch self {
        case .github: String(localized: "Pull Request", table: "Core", comment: "Hosting term")
        case .gitlab: String(localized: "Merge Request", table: "Core", comment: "Hosting term")
        }
    }

    /// «PR» или «MR».
    public var pullRequestAbbreviation: String {
        switch self {
        case .github: "PR"
        case .gitlab: "MR"
        }
    }
}
