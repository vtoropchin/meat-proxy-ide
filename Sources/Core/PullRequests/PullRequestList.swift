import Foundation

// Список PR/MR и статус CI: модели, правила и порт Core. Реализация порта — модуль Hosting.

/// PR/MR в списке: общая модель `PullRequest` и то, что нужно списку (автор, ревьюеры,
/// коммиты веток для CI и диффа).
public struct PullRequestListItem: Equatable, Sendable, Identifiable {
    public var pullRequest: PullRequest
    /// Логин автора.
    public var author: String
    /// Логины тех, у кого запрошено ревью.
    public var reviewers: [String]
    /// Последний коммит ветки PR/MR (полный hex); `nil`, если хостинг его не вернул.
    public var headSHA: String?
    /// Коммит целевой ветки, от которого считается дифф (GitHub `base.sha`); `nil` —
    /// берётся ветка цели на remote.
    public var baseSHA: String?
    /// Ветка PR/MR в этом же проекте, а не в форке.
    public var isFromSameRepository: Bool

    public init(
        pullRequest: PullRequest, author: String, reviewers: [String] = [], headSHA: String? = nil,
        baseSHA: String? = nil, isFromSameRepository: Bool = true
    ) {
        self.pullRequest = pullRequest
        self.author = author
        self.reviewers = reviewers
        self.headSHA = headSHA
        self.baseSHA = baseSHA
        self.isFromSameRepository = isFromSameRepository
    }

    public var id: Int { pullRequest.number }
}

/// Фильтр списка (как вкладки Pull Requests в JetBrains).
public enum PullRequestFilter: String, Equatable, Sendable, CaseIterable, Identifiable {
    /// Открытые PR/MR текущего пользователя.
    case mine
    /// Все открытые.
    case all
    /// Ревью запрошено у текущего пользователя.
    case reviewRequested

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .mine: String(localized: "Mine", table: "Core", comment: "Pull request list filter")
        case .all: String(localized: "All", table: "Core", comment: "Pull request list filter")
        case .reviewRequested: String(localized: "Review Requested", table: "Core", comment: "Pull request list filter")
        }
    }

    /// Подходит ли PR/MR. Пользователь неизвестен — «мои» и «на ревью» пусты.
    /// Логины сравниваются без учёта регистра (так их сравнивают GitHub и GitLab).
    public func matches(_ item: PullRequestListItem, user: String?) -> Bool {
        switch self {
        case .all: return true
        case .mine:
            guard let user else { return false }
            return item.author.lowercased() == user.lowercased()
        case .reviewRequested:
            guard let user else { return false }
            return item.reviewers.contains { $0.lowercased() == user.lowercased() }
        }
    }
}

/// Состояние CI: одной проверки (job, check run) или всего коммита.
public enum CIState: String, Equatable, Sendable, CaseIterable {
    /// Проверок нет.
    case none
    /// Ждёт запуска (в очереди, создан, ждёт ресурса, ручной запуск).
    case pending
    case running
    case success
    case failure
    case canceled
    /// Пропущена (GitHub `skipped`/`neutral`, GitLab `skipped`).
    case skipped

    /// Ещё изменится: стоит обновлять чаще.
    public var isInProgress: Bool { self == .pending || self == .running }

    public var title: String {
        switch self {
        case .none: String(localized: "No checks", table: "Core", comment: "CI state")
        case .pending: String(localized: "Pending", table: "Core", comment: "CI state")
        case .running: String(localized: "Running", table: "Core", comment: "CI state")
        case .success: String(localized: "Passed", table: "Core", comment: "CI state")
        case .failure: String(localized: "Failed", table: "Core", comment: "CI state")
        case .canceled: String(localized: "Canceled", table: "Core", comment: "CI state")
        case .skipped: String(localized: "Skipped", table: "Core", comment: "CI state")
        }
    }

    /// Общее состояние нескольких проверок: упавшая проверка важнее отменённой, та — важнее
    /// идущей, идущая — ожидающей; успех — если все прошли или пропущены (хотя бы одна прошла).
    public static func combined(_ states: [CIState]) -> CIState {
        let present = Set(states).subtracting([.none])
        for state in [CIState.failure, .canceled, .running, .pending, .success, .skipped] where present.contains(state) {
            return state
        }
        return .none
    }
}

/// Одна проверка CI: check run или commit status (GitHub), job (GitLab).
public struct CICheck: Equatable, Sendable, Identifiable {
    public var name: String
    public var state: CIState
    /// Страница проверки в веб-интерфейсе; `nil`, если хостинг её не дал.
    public var webURL: String?

    public init(name: String, state: CIState, webURL: String? = nil) {
        self.name = name
        self.state = state
        self.webURL = webURL
    }

    public var id: String { name + "\u{0}" + (webURL ?? "") }
}

/// Статус CI коммита: проверки и их общее состояние.
public struct CIStatus: Equatable, Sendable {
    public var checks: [CICheck]
    /// Страница пайплайна (GitLab); у GitHub — `nil`.
    public var webURL: String?

    public init(checks: [CICheck], webURL: String? = nil) {
        self.checks = checks
        self.webURL = webURL
    }

    public static let empty = CIStatus(checks: [])

    public var state: CIState { CIState.combined(checks.map(\.state)) }
}

/// Чтение PR/MR и CI хостинга (только чтение). Ошибки — `HostingError`.
public protocol PullRequestListing: Sendable {
    /// Открытые PR/MR проекта (до 100 последних).
    func openPullRequests(on connection: HostingConnection) async throws -> [PullRequestListItem]
    /// Проверки CI коммита (полный hex). Проверок нет — `CIStatus.empty`.
    func ciStatus(forCommit sha: String, on connection: HostingConnection) async throws -> CIStatus
}

extension HostingKind {
    /// Ссылка на коммиты PR/MR на сервере: её можно получить `git fetch`, даже если ветка
    /// удалена или PR/MR из форка.
    public func pullRequestHeadRef(_ number: Int) -> String {
        switch self {
        case .github: "refs/pull/\(number)/head"
        case .gitlab: "refs/merge-requests/\(number)/head"
        }
    }
}

extension ObjectID {
    /// Полный идентификатор объекта git: 40 (SHA-1) или 64 (SHA-256) шестнадцатеричных символа.
    /// Данные хостинга проверяются этим до передачи в git.
    public static func fullHex(_ text: String) -> ObjectID? {
        guard text.count == 40 || text.count == 64,
            text.unicodeScalars.allSatisfy({ ("0"..."9").contains($0) || ("a"..."f").contains($0) || ("A"..."F").contains($0) })
        else { return nil }
        return ObjectID(text.lowercased())
    }
}

extension PanelID {
    /// Панель списка PR/MR.
    public static let pullRequests: PanelID = "pullRequests"
}
