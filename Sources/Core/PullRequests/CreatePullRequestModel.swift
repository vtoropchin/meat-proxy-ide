import Foundation
import Observation

/// Вариант использования «Создать PR/MR из текущей ветки» (как Create Pull Request в JetBrains).
///
/// `load()` выбирает remote (remote upstream, иначе `origin`, иначе первый), подключение к
/// хостингу, целевую ветку (по умолчанию — ветка проекта по умолчанию на хостинге), заголовок
/// и описание из коммитов `<remote>/<target>..HEAD` и решает, нужен ли push ветки.
/// `create()` при необходимости публикует ветку (push с upstream) и создаёт PR/MR.
/// После создания — `created` и вызов `onCreated` (переход к PR/MR в приложении).
@MainActor
@Observable
public final class CreatePullRequestModel {
    public enum Phase: Equatable, Sendable {
        case loading
        /// Создать нельзя: причина для пользователя (detached HEAD, нет remote, нет токена).
        case unavailable(String)
        case ready
        /// Идёт push или запрос к хостингу; строка — что именно.
        case working(String)
        case created(PullRequest)
    }

    /// Нужен ли push ветки перед созданием.
    public enum PushRequirement: Equatable, Sendable {
        /// Ветка на remote совпадает с локальной.
        case none
        /// Ветки на этом remote нет (или upstream указывает в другое место): push с upstream.
        case publish
        /// На remote ветка есть, локально впереди на N коммитов.
        case ahead(Int)
    }

    public let repository: Repository

    public private(set) var phase: Phase = .loading
    /// Remote, на хостинге которого создаётся PR/MR.
    public private(set) var remote: Remote?
    public private(set) var connection: HostingConnection?
    /// Текущая ветка — источник PR/MR.
    public private(set) var sourceBranch = ""
    /// Ветки remote (без префикса remote), кроме `HEAD` и самой исходной.
    public private(set) var targetBranches: [String] = []
    public private(set) var targetBranch = ""
    /// Коммиты, которые войдут в PR/MR (новые первыми), если цель есть на remote.
    public private(set) var commits: [Commit] = []
    public private(set) var pushRequirement: PushRequirement = .none
    /// Отправить ветку перед созданием (по умолчанию — если push нужен).
    public var pushBeforeCreate = false
    public var title = ""
    public var body = ""
    public var isDraft = false
    /// Ошибка последнего `create()`; форма остаётся заполненной.
    public private(set) var failure: String?
    /// Вызывается после создания PR/MR.
    @ObservationIgnored public var onCreated: (@MainActor (PullRequest) -> Void)?

    @ObservationIgnored private let connect: @Sendable (Remote) async -> HostingConnection?
    @ObservationIgnored private let hostedRepository: any HostedRepositoryReading
    @ObservationIgnored private let creator: any PullRequestCreating
    @ObservationIgnored private var defaultTitle = ""
    @ObservationIgnored private var defaultBody = ""

    /// - Parameter connect: хостинг и токен remote (`HostingAccountsService.connection(for:)`).
    public init(
        repository: Repository, connect: @escaping @Sendable (Remote) async -> HostingConnection?,
        hostedRepository: any HostedRepositoryReading, creator: any PullRequestCreating
    ) {
        self.repository = repository
        self.connect = connect
        self.hostedRepository = hostedRepository
        self.creator = creator
    }

    /// «Pull Request» или «Merge Request» по хостингу remote.
    public var kindName: String { connection?.target.kind.pullRequestName ?? String(localized: "Pull Request", table: "Core", comment: "Hosting term") }

    /// Причина, по которой создать нельзя; `nil` — можно.
    public var problem: String? {
        guard phase == .ready else { return nil }
        if targetBranch.isEmpty { return String(localized: "Choose a target branch", table: "Core", comment: "Create PR/MR validation") }
        if targetBranch == sourceBranch { return String(localized: "The target branch is the current branch", table: "Core", comment: "Create PR/MR validation") }
        if title.trimmingWhitespace().isEmpty { return String(localized: "Enter a title", table: "Core", comment: "Create PR/MR validation") }
        return nil
    }

    public var canCreate: Bool { phase == .ready && problem == nil }

    // MARK: - Загрузка

    public func load() async {
        phase = .loading
        failure = nil
        await repository.refresh()
        guard let branch = repository.status?.branch else {
            phase = .unavailable(repository.refreshError.map { String(localized: "Cannot read the repository: \($0.message)", table: "Core", comment: "Create PR/MR error; %@ is the git message") }
                ?? String(localized: "Cannot read the repository", table: "Core", comment: "Create PR/MR error"))
            return
        }
        guard let name = branch.name else {
            phase = .unavailable(String(localized: "HEAD is detached: check out a branch to create a pull request from it.", table: "Core", comment: "Create PR/MR error"))
            return
        }
        sourceBranch = name
        let remotes: [Remote]
        do {
            remotes = try await repository.reader.remotes()
        } catch {
            phase = .unavailable(String(localized: "Cannot read remotes: \(String(describing: error))", table: "Core", comment: "Error; %@ is the technical reason"))
            return
        }
        guard let remote = PullRequestListModel.pullRequestRemote(upstream: branch.upstream, among: remotes) else {
            phase = .unavailable(String(localized: "The repository has no remotes. Add one with git remote add.", table: "Core", comment: "Error: no remotes configured"))
            return
        }
        self.remote = remote
        guard let connection = await connect(remote) else {
            phase = .unavailable(
                String(localized: "Remote \(remote.name) is not connected to GitHub or GitLab. Check Git → Remotes…", table: "Core", comment: "Error; %@ is the remote name"))
            return
        }
        self.connection = connection

        let prefix = remote.name + "/"
        let remoteBranches = repository.refs
            .filter { $0.kind == .remoteBranch && $0.shortName.hasPrefix(prefix) }
            .map { String($0.shortName.dropFirst(prefix.count)) }
            .filter { $0 != "HEAD" }
        targetBranches = remoteBranches.filter { $0 != name }.sorted()
        pushRequirement = Self.pushRequirement(
            branch: branch, remote: remote.name, remoteHasBranch: remoteBranches.contains(name))
        pushBeforeCreate = pushRequirement != .none

        let hostDefault = try? await hostedRepository.defaultBranch(on: connection)
        let target =
            [hostDefault, "main", "master"].compactMap { $0 }.first { targetBranches.contains($0) }
            ?? hostDefault ?? targetBranches.first ?? ""
        targetBranch = target
        await updateDefaults()
        phase = .ready
    }

    /// Сменить целевую ветку; заголовок и описание, которые пользователь не менял, пересчитываются.
    public func selectTarget(_ branch: String) async {
        guard branch != targetBranch else { return }
        targetBranch = branch
        await updateDefaults()
    }

    // MARK: - Создание

    public func create() async {
        guard canCreate, let remote, let connection else { return }
        failure = nil
        let abbreviation = connection.target.kind.pullRequestAbbreviation
        if pushBeforeCreate, pushRequirement != .none {
            phase = .working(String(localized: "Pushing \(sourceBranch) to \(remote.name)…", table: "Core", comment: "Activity; branch, then remote"))
            do {
                let publish = pushRequirement == .publish
                try await repository.push(
                    PushOptions(remote: remote.name, refspec: sourceBranch, setUpstream: publish))
                pushRequirement = .none
                pushBeforeCreate = false
            } catch {
                let message = GitFailureMessage(operation: String(localized: "Push", table: "Core", comment: "Operation name in a failure title: push"), error: error)
                failure = "\(message.title). \(message.explanation)"
                phase = .ready
                return
            }
        }
        phase = .working(String(localized: "Creating \(abbreviation)…", table: "Core", comment: "Activity; %@ is the new branch or request"))
        let draft = PullRequestDraft(
            sourceBranch: sourceBranch, targetBranch: targetBranch,
            title: title.trimmingWhitespace(), body: body, isDraft: isDraft)
        do {
            let created = try await creator.createPullRequest(draft, on: connection)
            phase = .created(created)
            onCreated?(created)
        } catch is CancellationError {
            phase = .ready
        } catch {
            failure = Self.describe(error, abbreviation: abbreviation, draft: draft, pushRequirement: pushRequirement)
            phase = .ready
        }
    }

    // MARK: - Правила

    /// Push нужен, если ветки на remote нет, upstream указывает в другое место или пропал,
    /// либо локальная ветка впереди upstream.
    nonisolated static func pushRequirement(branch: BranchStatus, remote: String, remoteHasBranch: Bool)
        -> PushRequirement
    {
        guard let name = branch.name, let upstream = branch.upstream, upstream == "\(remote)/\(name)",
            remoteHasBranch, let ahead = branch.ahead
        else { return .publish }
        return ahead > 0 ? .ahead(ahead) : .none
    }

    /// Заголовок и описание по умолчанию: один коммит — его тема и тело; несколько — имя
    /// ветки и список тем коммитов (старые первыми).
    nonisolated static func defaults(branch: String, commits: [Commit]) -> (title: String, body: String) {
        if commits.count == 1, let commit = commits.first {
            return (commit.subject, commit.body.trimmingWhitespace())
        }
        let title = humanize(branch)
        guard !commits.isEmpty else { return (title, "") }
        return (title, commits.reversed().map { "- \($0.subject)" }.joined(separator: "\n"))
    }

    /// `feature/add-login_form` → `Add login form`.
    nonisolated static func humanize(_ branch: String) -> String {
        let last = branch.split(separator: "/").last.map(String.init) ?? branch
        let words = last.split(whereSeparator: { $0 == "-" || $0 == "_" }).joined(separator: " ")
        guard let first = words.first else { return branch }
        return first.uppercased() + words.dropFirst()
    }

    nonisolated static func describe(
        _ error: any Error, abbreviation: String, draft: PullRequestDraft, pushRequirement: PushRequirement
    ) -> String {
        guard let error = error as? HostingError else { return String(localized: "Cannot create the \(abbreviation): \(String(describing: error))", table: "Core", comment: "Create error; PR or MR, then the technical reason") }
        let details = error.message.isEmpty ? "" : " (\(error.message))"
        switch error.kind {
        case .rejected:
            let hint =
                pushRequirement == .publish
                ? String(localized: "The branch \(draft.sourceBranch) is not on the server: push it first.", table: "Core", comment: "Hint; %@ is the branch")
                : String(localized: "A \(abbreviation) from \(draft.sourceBranch) to \(draft.targetBranch) may already exist.", table: "Core", comment: "Hint; PR or MR, source branch, target branch")
            return String(localized: "The server rejected the \(abbreviation). \(hint)\(details)", table: "Core", comment: "Create error; PR or MR, a hint sentence, optional server details in parentheses")
        case .unauthorized:
            return String(localized: "The token is not allowed to create a \(abbreviation) in this project\(details)", table: "Core", comment: "Create error; PR or MR, then optional server details in parentheses")
        case .notFound:
            return String(localized: "The project or branch was not found on the server\(details)", table: "Core", comment: "Create error; %@ is optional server details in parentheses")
        case .rateLimited:
            return String(localized: "The API rate limit is exhausted; try again later\(details)", table: "Core", comment: "Hosting error; %@ is optional server details in parentheses")
        case .networkUnavailable:
            return String(localized: "The server is unreachable\(details)", table: "Core", comment: "Hosting error; %@ is optional server details in parentheses")
        case .untrustedCertificate:
            return String(localized: "The server certificate is not trusted. Pin it in Git → Remotes…", table: "Core", comment: "Hosting error")
        case .unexpectedResponse:
            return String(localized: "Unexpected response from the server\(details)", table: "Core", comment: "Hosting error; %@ is optional server details in parentheses")
        }
    }

    private func updateDefaults() async {
        let target = targetBranch
        let loaded = await loadCommits()
        // Цель сменили, пока читался лог: результат устарел, его применит более поздний вызов.
        guard target == targetBranch else { return }
        commits = loaded
        let (newTitle, newBody) = Self.defaults(branch: sourceBranch, commits: commits)
        if title == defaultTitle { title = newTitle }
        if body == defaultBody { body = newBody }
        defaultTitle = newTitle
        defaultBody = newBody
    }

    /// Коммиты `<remote>/<target>..HEAD`; цели нет на remote — пусто.
    private func loadCommits() async -> [Commit] {
        guard let remote, !targetBranch.isEmpty else { return [] }
        let base = "\(remote.name)/\(targetBranch)"
        guard repository.refs.contains(where: { $0.kind == .remoteBranch && $0.shortName == base }) else { return [] }
        let query = LogQuery(revisions: .revisions(["\(base)..HEAD"]), maxCount: 200, topoOrder: false)
        return (try? await repository.reader.log(query)) ?? []
    }
}
