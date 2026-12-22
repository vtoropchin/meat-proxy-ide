import Foundation
import Observation

/// Вариант использования «Список PR/MR» (панель Pull Requests, как в JetBrains).
///
/// `load()` выбирает remote (как создание PR/MR: remote upstream, иначе `origin`, иначе
/// первый), подключение к хостингу, пользователя, открытые PR/MR и статус CI текущей ветки.
/// `select(_:)` показывает CI и изменённые файлы PR/MR (`fileList`); дифф файла — вкладка
/// `diffTab(for:)` (коммиты PR/MR при необходимости получаются `git fetch` без новых ссылок).
/// `runAutoRefresh()` перечитывает список и CI, чаще — пока CI идёт.
/// Только чтение: комментарии и approve — в браузере.
@MainActor
@Observable
public final class PullRequestListModel {
    public enum Phase: Equatable, Sendable {
        /// `load()` ещё не вызывался.
        case idle
        case loading
        /// Показать список нельзя: причина для пользователя (нет remote, нет токена).
        case unavailable(String)
        case ready
    }

    /// Состояние чтения изменённых файлов выбранного PR/MR; сами файлы — в `fileList`.
    public enum FilesState: Equatable, Sendable {
        case loading
        case loaded
        case failed(String)
    }

    public let repository: Repository

    public private(set) var phase: Phase = .idle
    /// Ошибка последнего обновления; прежний список остаётся на экране.
    public private(set) var failure: String?
    /// Идёт обновление (первая загрузка — `phase == .loading`).
    public private(set) var isRefreshing = false
    public private(set) var remote: Remote?
    public private(set) var connection: HostingConnection?
    /// Логин пользователя на хостинге; `nil` — не получен («Mine» и «Review Requested» пусты).
    public private(set) var user: String?
    /// Открытые PR/MR в порядке хостинга (новые первыми).
    public private(set) var items: [PullRequestListItem] = []
    public var filter: PullRequestFilter = .all

    /// Текущая ветка; `nil` при detached HEAD.
    public private(set) var currentBranch: String?
    /// Коммит, CI которого показан для текущей ветки (PR/MR ветки, иначе upstream, иначе HEAD).
    public private(set) var currentBranchCommit: ObjectID?
    /// CI текущей ветки; `nil` — ещё не прочитан или не удалось прочитать.
    public private(set) var currentBranchCI: CIStatus?

    public private(set) var selectedNumber: Int?
    public private(set) var selectedCI: CIStatus?
    public private(set) var files: FilesState?
    /// Список изменённых файлов выбранного PR/MR: тот же, что у коммита в Git log (дерево или
    /// плоский, выбранный файл, свёрнутые каталоги, соседи F7).
    public let fileList: CommitFileListState
    /// Коммиты, между которыми показывается дифф выбранного PR/MR.
    public private(set) var diffRange: (base: ObjectID, head: ObjectID)?

    @ObservationIgnored private let connect: @Sendable (Remote) async -> HostingConnection?
    @ObservationIgnored private let listing: any PullRequestListing
    @ObservationIgnored private let accounts: any HostingAccountReading
    @ObservationIgnored private let sleep: @Sendable (Duration) async throws -> Void
    /// Пользователь известен для этого сервера (хост и вид, без проекта).
    @ObservationIgnored private var userServer: HostingTarget?
    /// Номер выбора: устаревшие загрузки выбора не применяются.
    @ObservationIgnored private var selectionGeneration = 0
    @ObservationIgnored private var loadGeneration = 0
    /// Версия PR/MR, для которой последний раз загружались файлы выбора (удачно или нет):
    /// автообновление перечитывает файлы, только когда она сменилась.
    @ObservationIgnored private var attempted: Revision?

    /// Интервал автообновления, пока CI идёт, и без идущего CI.
    public static let activeRefreshInterval: Duration = .seconds(30)
    public static let idleRefreshInterval: Duration = .seconds(120)

    /// - Parameters:
    ///   - connect: хостинг и токен remote (`HostingAccountsService.connection(for:)`).
    ///   - fileListMode: режим списка файлов, общий с Git log; `nil` — свой (тесты).
    ///   - sleep: пауза автообновления (в тестах — управляемая).
    public init(
        repository: Repository, connect: @escaping @Sendable (Remote) async -> HostingConnection?,
        listing: any PullRequestListing, accounts: any HostingAccountReading,
        fileListMode: CommitFileListViewModeModel? = nil,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.repository = repository
        self.connect = connect
        self.listing = listing
        self.accounts = accounts
        self.sleep = sleep
        fileList = CommitFileListState(mode: fileListMode ?? CommitFileListViewModeModel())
    }

    /// «Pull Requests» или «Merge Requests».
    public var kindName: String {
        switch connection?.target.kind {
        case .gitlab: String(localized: "Merge Requests", table: "Core", comment: "Panel title")
        case .github, nil: String(localized: "Pull Requests", table: "Core", comment: "Panel title")
        }
    }

    /// PR/MR под текущим фильтром.
    public var visibleItems: [PullRequestListItem] {
        items.filter { filter.matches($0, user: user) }
    }

    public var selectedItem: PullRequestListItem? {
        selectedNumber.flatMap { number in items.first { $0.pullRequest.number == number } }
    }

    /// Открытый PR/MR текущей ветки.
    public var currentBranchItem: PullRequestListItem? {
        guard let currentBranch else { return nil }
        // PR из форка с тем же именем ветки (`someone:main`) — не PR текущей ветки.
        return items.first { $0.isFromSameRepository && $0.pullRequest.sourceBranch == currentBranch }
    }

    /// «Create Pull Request…» / «Create Merge Request…» по виду хостинга. До подключения к
    /// хостингу (нет токена, нет remote) — общее «Pull Request».
    public var createActionTitle: String {
        let name = connection?.target.kind.pullRequestName ?? String(localized: "Pull Request", table: "Core", comment: "Hosting term")
        return String(localized: "Create \(name)…", table: "Core", comment: "Create button tooltip; argument is Pull Request or Merge Request")
    }

    /// Можно ли создать PR/MR из панели. Нельзя при detached HEAD и когда у текущей ветки
    /// уже есть открытый PR/MR. Нет токена или remote (`.unavailable`) — можно: лист сам
    /// покажет причину. Пока список не загружен, ветка неизвестна — можно.
    public var createAvailability: CreatePullRequestAvailability {
        guard phase != .idle, phase != .loading else { return .available }
        guard let currentBranch else { return .unavailable(String(localized: "Cannot create from a detached HEAD", table: "Core", comment: "Reason the create button is disabled")) }
        if let item = currentBranchItem {
            let name = connection?.target.kind.pullRequestAbbreviation ?? "PR"
            return .unavailable(String(localized: "\(name) #\(item.pullRequest.number) is already open for \(currentBranch)", table: "Core", comment: "Reason the create button is disabled; arguments are PR or MR, number, branch"))
        }
        return .available
    }

    /// Пауза до следующего автообновления: короче, пока какой-то показанный CI идёт.
    public var nextRefreshInterval: Duration {
        let states = [currentBranchCI?.state, selectedCI?.state].compactMap { $0 }
        return states.contains(where: \.isInProgress) ? Self.activeRefreshInterval : Self.idleRefreshInterval
    }

    // MARK: - Загрузка

    /// Прочитать всё заново. Повторный вызов — обновление: список остаётся на экране.
    public func load() async {
        loadGeneration += 1
        let generation = loadGeneration
        if phase != .ready { phase = .loading }
        isRefreshing = true
        defer { if generation == loadGeneration { isRefreshing = false } }

        await repository.refresh()
        guard generation == loadGeneration else { return }
        let branch = repository.status?.branch
        currentBranch = branch?.name
        let remotes: [Remote]
        do {
            remotes = try await repository.reader.remotes()
        } catch {
            return unavailable(String(localized: "Cannot read remotes: \(String(describing: error))", table: "Core", comment: "Error; %@ is the technical reason"), generation)
        }
        guard let remote = Self.pullRequestRemote(upstream: branch?.upstream, among: remotes) else {
            return unavailable(String(localized: "The repository has no remotes. Add one with git remote add.", table: "Core", comment: "Error: no remotes configured"), generation)
        }
        guard let connection = await connect(remote) else {
            return unavailable(
                String(localized: "Remote \(remote.name) is not connected to GitHub or GitLab. Check Git → Remotes…", table: "Core", comment: "Error; %@ is the remote name"), generation)
        }
        guard generation == loadGeneration else { return }
        if self.connection?.target != connection.target { resetForNewProject() }
        self.remote = remote
        self.connection = connection

        await loadUser(connection, generation: generation)
        let loaded: [PullRequestListItem]
        do {
            loaded = try await listing.openPullRequests(on: connection)
        } catch is CancellationError {
            return
        } catch {
            guard generation == loadGeneration else { return }
            failure = Self.describe(error, what: connection.target.kind == .gitlab
                ? String(localized: "the merge requests", table: "Core", comment: "Object of “Cannot load …” and “not allowed to read …”")
                : String(localized: "the pull requests", table: "Core", comment: "Object of “Cannot load …” and “not allowed to read …”"))
            if phase != .ready { phase = .unavailable(failure ?? "") }
            return
        }
        guard generation == loadGeneration else { return }
        items = loaded
        failure = nil
        phase = .ready
        await loadCurrentBranchCI(connection, branch: branch, generation: generation)
        await refreshSelection(generation: generation)
    }

    /// Показать PR/MR (после создания): перечитать список и выбрать его.
    public func show(_ pullRequest: PullRequest) async {
        await load()
        if !filter.matches(
            items.first { $0.pullRequest.number == pullRequest.number }
                ?? PullRequestListItem(pullRequest: pullRequest, author: ""), user: user)
        {
            filter = .all
        }
        await select(pullRequest.number)
    }

    /// Автообновление, пока задача не отменена (окно закрыто). Пока `isVisible` ложно
    /// (панель скрыта), запросы не делаются.
    public func runAutoRefresh(isVisible: @escaping @MainActor () -> Bool = { true }) async {
        while !Task.isCancelled {
            do {
                try await sleep(nextRefreshInterval)
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            if isVisible() { await load() }
        }
    }

    // MARK: - Выбор

    /// Выбрать PR/MR: прочитать его CI и изменённые файлы. `nil` — снять выбор.
    public func select(_ number: Int?) async {
        selectionGeneration += 1
        let generation = selectionGeneration
        let samePullRequest = selectedNumber == number
        let previous = attempted
        selectedNumber = number
        selectedCI = nil
        diffRange = nil
        attempted = nil
        fileList.beginLoading(resetSelection: !samePullRequest)
        guard let item = selectedItem, let connection, let remote else {
            files = nil
            return
        }
        attempted = Revision(item)
        // Новые base или head: выделенный файл показывал бы прежний дифф.
        if samePullRequest, previous != attempted { fileList.selectFile(nil) }
        files = .loading
        async let ci = Self.readCI(item.headSHA, listing: listing, connection: connection)
        let filesResult = await loadFiles(item, remote: remote, kind: connection.target.kind)
        let ciResult = await ci
        guard generation == selectionGeneration else { return }
        selectedCI = ciResult
        switch filesResult {
        case .success(let (range, changed)):
            diffRange = range
            fileList.setFiles(changed)
            files = .loaded
        case .failure(let message):
            files = .failed(message.text)
        }
    }

    /// Вкладка диффа файла из списка файлов выбранного PR/MR: закрепляет base и head, с
    /// которыми открыта. `nil` — файлы не загружены или пути в списке нет.
    public func diffTab(for path: RepoPath) -> CommitDiffTab? {
        guard let diffRange, let selectedNumber, let kind = connection?.target.kind,
            let file = fileList.files?.first(where: { $0.path == path })
        else { return nil }
        return CommitDiffTab(
            commit: diffRange.head, path: path, oldPath: file.oldPath,
            pullRequest: PullRequestDiffOrigin(number: selectedNumber, kind: kind, base: diffRange.base))
    }

    /// Показывает ли список файлы того же PR/MR и тех же base и head, что вкладка `tab`.
    public func shows(_ tab: CommitDiffTab) -> Bool {
        guard let origin = tab.pullRequest, let diffRange else { return false }
        return origin.number == selectedNumber && origin.base == diffRange.base && tab.commit == diffRange.head
    }

    /// Сосед файла вкладки в порядке показа списка; `nil` — край списка или вкладка не из этого
    /// списка (`shows`).
    public func neighborFile(in tab: CommitDiffTab, direction: DiffStepDirection) -> RepoPath? {
        shows(tab) ? fileList.neighbor(of: tab.path, direction: direction) : nil
    }

    // MARK: - Правила

    /// Remote для PR/MR: remote upstream текущей ветки, иначе `origin`, иначе первый.
    public nonisolated static func pullRequestRemote(upstream: String?, among remotes: [Remote]) -> Remote? {
        let upstreamRemote = upstream.flatMap { BranchesModel.remote(of: $0, among: remotes) }
        return remotes.first { $0.name == upstreamRemote } ?? remotes.first { $0.name == "origin" } ?? remotes.first
    }

    /// Коммит для CI текущей ветки: голова её PR/MR, иначе upstream (то, что видит CI), иначе HEAD.
    public nonisolated static func ciCommit(
        branch: BranchStatus?, pullRequest: PullRequestListItem?, refs: [Ref]
    ) -> ObjectID? {
        if let sha = pullRequest?.headSHA.flatMap(ObjectID.fullHex) { return sha }
        if let upstream = branch?.upstream,
            let ref = refs.first(where: { $0.kind == .remoteBranch && $0.fullName == "refs/remotes/\(upstream)" })
        {
            return ref.target
        }
        return branch?.head
    }

    nonisolated static func describe(_ error: any Error, what: String) -> String {
        guard let error = error as? HostingError else { return String(localized: "Cannot load \(what): \(String(describing: error))", table: "Core", comment: "Error; what could not be loaded, then the technical reason") }
        let details = error.message.isEmpty ? "" : " (\(error.message))"
        switch error.kind {
        case .unauthorized: return String(localized: "The token is not allowed to read \(what)\(details)", table: "Core", comment: "Error; what cannot be read, then optional server details in parentheses")
        case .notFound: return String(localized: "The project was not found on the server\(details)", table: "Core", comment: "Hosting error; %@ is optional server details in parentheses")
        case .rateLimited: return String(localized: "The API rate limit is exhausted; try again later\(details)", table: "Core", comment: "Hosting error; %@ is optional server details in parentheses")
        case .networkUnavailable: return String(localized: "The server is unreachable\(details)", table: "Core", comment: "Hosting error; %@ is optional server details in parentheses")
        case .untrustedCertificate: return String(localized: "The server certificate is not trusted. Pin it in Git → Remotes…", table: "Core", comment: "Hosting error")
        case .rejected, .unexpectedResponse: return String(localized: "Unexpected response from the server\(details)", table: "Core", comment: "Hosting error; %@ is optional server details in parentheses")
        }
    }

    // MARK: - Внутреннее

    private func unavailable(_ message: String, _ generation: Int) {
        guard generation == loadGeneration else { return }
        resetForNewProject()
        remote = nil
        connection = nil
        phase = .unavailable(message)
    }

    private func resetForNewProject() {
        // Загрузка выбора старого проекта, если идёт, не применится.
        selectionGeneration += 1
        attempted = nil
        items = []
        user = nil
        userServer = nil
        currentBranchCI = nil
        currentBranchCommit = nil
        selectedNumber = nil
        selectedCI = nil
        files = nil
        fileList.beginLoading(resetSelection: true)
        diffRange = nil
        failure = nil
    }

    private func loadUser(_ connection: HostingConnection, generation: Int) async {
        var server = connection.target
        server.projectPath = ""
        guard userServer != server || user == nil else { return }
        let account = try? await accounts.account(on: connection.target, token: connection.token)
        guard generation == loadGeneration else { return }
        if let account {
            user = account.username
            userServer = server
        }
    }

    private func loadCurrentBranchCI(_ connection: HostingConnection, branch: BranchStatus?, generation: Int) async {
        guard let commit = Self.ciCommit(branch: branch, pullRequest: currentBranchItem, refs: repository.refs) else {
            currentBranchCommit = nil
            currentBranchCI = nil
            return
        }
        let status = await Self.readCI(commit.hex, listing: listing, connection: connection)
        guard generation == loadGeneration else { return }
        currentBranchCommit = commit
        currentBranchCI = status
    }

    /// После обновления списка: выбранный PR/MR закрыт — выбор снимается; иначе CI
    /// перечитывается, а файлы — если сменились head, base или цель PR/MR.
    private func refreshSelection(generation: Int) async {
        guard let number = selectedNumber else { return }
        guard let item = items.first(where: { $0.pullRequest.number == number }) else {
            await select(nil)
            return
        }
        guard let connection else { return }
        if Revision(item) != attempted {
            await select(number)
            return
        }
        let selection = selectionGeneration
        let status = await Self.readCI(item.headSHA, listing: listing, connection: connection)
        guard generation == loadGeneration, selection == selectionGeneration else { return }
        selectedCI = status
    }

    /// CI коммита; ошибка чтения — `nil` (статус «неизвестен», список при этом работает).
    private nonisolated static func readCI(
        _ sha: String?, listing: any PullRequestListing, connection: HostingConnection
    ) async -> CIStatus? {
        guard let sha = sha.flatMap(ObjectID.fullHex) else { return nil }
        return try? await listing.ciStatus(forCommit: sha.hex, on: connection)
    }

    /// Что определяет дифф PR/MR. Имя цели — для хостинга, не сообщающего base (GitLab).
    private struct Revision: Equatable {
        var head: ObjectID?
        var base: ObjectID?
        var targetBranch: String

        init(_ item: PullRequestListItem) {
            head = item.headSHA.flatMap(ObjectID.fullHex)
            base = item.baseSHA.flatMap(ObjectID.fullHex)
            targetBranch = item.pullRequest.targetBranch
        }
    }

    private struct FilesFailure: Error {
        var text: String
    }

    /// Файлы PR/MR — дифф `base...head` из локального репозитория. Нет коммитов локально —
    /// `git fetch <remote> <ref PR/MR> refs/heads/<цель>` (без новых ссылок; remote-ветка цели
    /// обновляется — от неё считается база, если хостинг её не дал) и повтор.
    private func loadFiles(_ item: PullRequestListItem, remote: Remote, kind: HostingKind) async
        -> Result<((base: ObjectID, head: ObjectID), [CommitFile]), FilesFailure>
    {
        guard let head = item.headSHA.flatMap(ObjectID.fullHex) else {
            return .failure(FilesFailure(text: String(localized: "The server did not report the commits of this \(kind.pullRequestAbbreviation).", table: "Core", comment: "Error; %@ is PR or MR")))
        }
        let target = item.pullRequest.targetBranch
        // Без базы от хостинга локальная remote-ветка цели может отстать (лишние файлы в
        // диффе) — тогда сначала fetch.
        if item.baseSHA.flatMap(ObjectID.fullHex) != nil, let base = baseCommit(item, remote: remote),
            let changed = try? await changedFiles(base: base, head: head) {
            return .success(((base, head), changed))
        }
        // Имя цели приходит с сервера и попадает в refspec: `:` или `*` создали бы ссылки.
        guard BranchName.problem(with: target) == nil else {
            return .failure(FilesFailure(text: String(localized: "The target branch name \"\(target)\" is not a valid branch name.", table: "Core", comment: "Error; %@ is the branch name")))
        }
        do {
            try await repository.fetch(
                FetchOptions(
                    remote: remote.name, prune: false,
                    refspecs: [kind.pullRequestHeadRef(item.pullRequest.number), "refs/heads/\(target)"]))
        } catch {
            let message = GitFailureMessage(operation: String(localized: "Fetch", table: "Core", comment: "Operation name in a failure title: fetch"), error: error)
            return .failure(FilesFailure(text: String(localized: "Cannot fetch the commits: \(message.title). \(message.explanation)", table: "Core", comment: "Error; failure title, then its explanation")))
        }
        guard let base = baseCommit(item, remote: remote) else {
            return .failure(FilesFailure(text: String(localized: "The target branch \(target) is not on \(remote.name).", table: "Core", comment: "Error; branch, then remote")))
        }
        do {
            return .success(((base, head), try await changedFiles(base: base, head: head)))
        } catch {
            return .failure(FilesFailure(text: String(localized: "Cannot read the changes: \(String(describing: error))", table: "Core", comment: "Error; %@ is the technical reason")))
        }
    }

    private func baseCommit(_ item: PullRequestListItem, remote: Remote) -> ObjectID? {
        if let base = item.baseSHA.flatMap(ObjectID.fullHex) { return base }
        let name = "refs/remotes/\(remote.name)/\(item.pullRequest.targetBranch)"
        return repository.refs.first { $0.kind == .remoteBranch && $0.fullName == name }?.target
    }

    private func changedFiles(base: ObjectID, head: ObjectID) async throws -> [CommitFile] {
        try await repository.reader.diff(.range(base: base, head: head), paths: [], contextLines: 0).map(CommitFile.init)
    }
}

/// Доступность создания PR/MR из панели.
public enum CreatePullRequestAvailability: Equatable, Sendable {
    case available
    /// Причина для подсказки.
    case unavailable(String)

    public var isAvailable: Bool { self == .available }
    public var reason: String? {
        if case .unavailable(let reason) = self { reason } else { nil }
    }
}
