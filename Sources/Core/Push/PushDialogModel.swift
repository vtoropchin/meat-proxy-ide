import Foundation
import Observation

/// Окно «Push Commits» (как диалог push в PhpStorm): исходящие коммиты текущей ветки, remote и
/// ветка назначения, файлы выбранного коммита или всей ветки, Push и Force Push.
///
/// Одна модель на окно проекта. Коммиты читаются через `Repository.reader`, push идёт методом
/// `Repository.push`, поэтому снимок репозитория обновляется сам. Ошибка git остаётся в `failure`
/// (окно не закрывается), успех сообщает `onPushed` — владелец закрывает окно и показывает
/// сообщение в статус-баре.
@MainActor
@Observable
public final class PushDialogModel {
    /// Что выбрано слева: строка ветки (файлы всего диапазона) или один коммит.
    public enum Selection: Equatable, Sendable {
        case branch
        case commit(ObjectID)
    }

    public let projectName: String
    public let repository: Repository
    /// Защищённые ветки и выбор тегов: общие с Settings.
    public let settings: PushSettingsModel
    /// Файлы выбранного коммита или всего диапазона (режим дерево/список общий для приложения).
    public let files: CommitFileListState

    /// Текущая ветка, которую отправляет окно.
    public private(set) var branchName = ""
    public private(set) var remotes: [Remote] = []
    /// Выбранный remote.
    public private(set) var remote = ""
    /// Ветка назначения на remote. Правка перечитывает коммиты (с небольшой паузой в наборе).
    public var targetBranch = "" {
        didSet {
            guard isConfigured, targetBranch != oldValue else { return }
            scheduleReload(after: Self.typingDelay)
        }
    }
    /// Ветка назначения уже есть на remote; нет — в окне метка «New».
    public private(set) var targetExists = false
    /// У ветки есть upstream: без него push задаёт его (`--set-upstream`).
    public private(set) var hasUpstream = false
    public private(set) var commits: [Commit] = []
    /// Коммитов больше `PushCommitRange.limit`: показаны первые.
    public private(set) var isTruncated = false
    /// Сколько коммитов целевой ветки remote нет в локальной.
    public private(set) var behindCount = 0
    public private(set) var selection: Selection = .branch
    public private(set) var isLoading = false
    /// Состояние нельзя прочитать: окно показывает только это сообщение.
    public private(set) var loadFailure: GitFailureMessage?
    public private(set) var filesError: GitError?
    public private(set) var isPushing = false
    /// Ошибка последнего push (отказ remote, нет доступа); окно остаётся открытым.
    public private(set) var failure: GitFailureMessage?
    /// Push выполнен.
    public private(set) var isFinished = false

    @ObservationIgnored private let onPushed: @MainActor (String) -> Void
    @ObservationIgnored private let sleep: @Sendable (Duration) async throws -> Void
    @ObservationIgnored private var isConfigured = false
    @ObservationIgnored private var reloadTask: Task<Void, Never>?
    @ObservationIgnored private var reloadGeneration = 0
    @ObservationIgnored private var filesTask: Task<Void, Never>?
    @ObservationIgnored private var filesGeneration = 0
    @ObservationIgnored private var targetRefCommit: ObjectID?

    /// Пауза после последнего символа в поле ветки до перечитывания коммитов.
    static let typingDelay: Duration = .milliseconds(250)

    /// - Parameters:
    ///   - onPushed: push выполнен; аргумент — сообщение для статус-бара.
    ///   - sleep: пауза набора; в тестах мгновенная.
    public init(
        repository: Repository, projectName: String, settings: PushSettingsModel,
        fileListMode: CommitFileListViewModeModel,
        onPushed: @escaping @MainActor (String) -> Void = { _ in },
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.repository = repository
        self.projectName = projectName
        self.settings = settings
        files = CommitFileListState(mode: fileListMode)
        self.onPushed = onPushed
        self.sleep = sleep
    }

    // MARK: - Состояние для окна

    /// Выбранный коммит; `nil` — выбрана строка ветки.
    public var selectedCommit: Commit? {
        guard case .commit(let id) = selection else { return nil }
        return commits.first { $0.id == id }
    }

    public var nothingToPush: Bool { !isLoading && loadFailure == nil && commits.isEmpty }

    /// Причина, по которой имя ветки назначения не подходит; `nil` — подходит.
    public var targetProblem: String? { BranchName.problem(with: targetBranch) }

    public var canPush: Bool {
        !isLoading && !isPushing && !isFinished && loadFailure == nil && !commits.isEmpty && !remote.isEmpty
            && targetProblem == nil
    }

    public var isTargetProtected: Bool { settings.isProtected(targetBranch) }

    /// Force Push запрещён для защищённой ветки назначения.
    public var canForcePush: Bool { canPush && !isTargetProtected }

    /// Подсказка к недоступному Force Push защищённой ветки; `nil` — ветка не защищена.
    public var forcePushBlockedReason: String? {
        isTargetProtected
            ? String(localized: "Force push to \(targetBranch) is prohibited", table: "Core", comment: "Tooltip of the disabled Force Push item; %@ is the target branch")
            : nil
    }

    /// Предупреждение «на remote есть коммиты, которых нет в локальной ветке»; `nil` — нет.
    public var behindWarning: String? {
        switch behindCount {
        case ..<1: nil
        case 1: String(localized: "1 commit on the remote is not in the local branch", table: "Core", comment: "Push window warning; exactly one commit")
        default: String(localized: "\(behindCount) commits on the remote are not in the local branch", table: "Core", comment: "Push window warning; number of commits (plural)")
        }
    }

    /// Ветка назначения целиком: `origin/main`.
    public var destination: String { "\(remote)/\(targetBranch)" }

    // MARK: - Загрузка

    /// Первое чтение: ветка, remote и ветка назначения по умолчанию, исходящие коммиты.
    public func load() async {
        isLoading = true
        if repository.status == nil { await repository.refresh() }
        guard let branch = repository.status?.branch, let name = branch.name else {
            loadFailure = Self.failure(String(localized: "HEAD is detached: check out a branch to push.", table: "Core", comment: "Push error"))
            isLoading = false
            return
        }
        let remotes: [Remote]
        do {
            remotes = try await repository.reader.remotes()
        } catch {
            loadFailure = GitFailureMessage(operation: Self.operationName, error: error)
            isLoading = false
            return
        }
        guard let remote = PushCommitRange.defaultRemote(upstream: branch.upstream, remotes: remotes) else {
            loadFailure = Self.failure(String(localized: "The repository has no remotes. Add one with git remote add.", table: "Core", comment: "Error: no remotes configured"))
            isLoading = false
            return
        }
        loadFailure = nil
        branchName = name
        self.remotes = remotes
        self.remote = remote
        isConfigured = false
        targetBranch = PushCommitRange.defaultTarget(branch: name, upstream: branch.upstream, remote: remote)
        isConfigured = true
        await runReload()
    }

    /// Перечитать коммиты, например при возврате в окно: ссылки могли измениться (fetch, новый коммит).
    public func reload() async {
        guard !isPushing else { return }
        guard isConfigured else {
            // Первое чтение не удалось (remote появился позже, временная ошибка): пробуем заново.
            if loadFailure != nil { await load() }
            return
        }
        await repository.refresh()
        guard !isPushing else { return }
        guard repository.status?.branch.name == branchName else {
            // Ветку переключили под окном: настройки по умолчанию — для новой.
            await load()
            return
        }
        // Без индикатора загрузки: возврат в окно не должен мигать.
        await runReload()
    }

    /// Другой remote: ветка назначения возвращается к значению по умолчанию для него.
    public func selectRemote(_ name: String) {
        guard remotes.contains(where: { $0.name == name }), name != remote else { return }
        remote = name
        let upstream = repository.status?.branch.upstream
        isConfigured = false
        targetBranch = PushCommitRange.defaultTarget(branch: branchName, upstream: upstream, remote: name)
        isConfigured = true
        scheduleReload(after: .zero)
    }

    /// Ожидание идущего перечитывания (тесты).
    public func waitUntilLoaded() async {
        while let task = reloadTask {
            await task.value
            if reloadTask == task { break }
        }
        await filesTask?.value
    }

    private func scheduleReload(after delay: Duration) {
        reloadTask?.cancel()
        reloadGeneration += 1
        let generation = reloadGeneration
        isLoading = true
        reloadTask = Task {
            if delay > .zero {
                try? await sleep(delay)
                if Task.isCancelled { return }
            }
            await loadCommits(generation: generation)
        }
    }

    private func runReload() async {
        reloadTask?.cancel()
        reloadGeneration += 1
        let generation = reloadGeneration
        await loadCommits(generation: generation)
    }

    private func loadCommits(generation: Int) async {
        let reader = repository.reader
        let refs = repository.refs
        let upstream = repository.status?.branch.upstream
        let (remote, target) = (self.remote, targetBranch)
        hasUpstream = upstream != nil
        let outgoing = PushCommitRange.outgoingRevisions(upstream: upstream, remote: remote, target: target, remoteRefs: refs)
        let incoming = PushCommitRange.incomingRevisions(remote: remote, target: target, refs: refs)
        let targetRef = refs.first { $0.fullName == "refs/remotes/\(remote)/\(target)" }
        var truncated = false
        let result: Result<(commits: [Commit], behind: Int), GitError>
        do {
            var commits = try await reader.log(
                LogQuery(revisions: .revisions(outgoing), maxCount: PushCommitRange.limit + 1))
            let behind: Int
            if let incoming {
                behind = try await reader.log(
                    LogQuery(revisions: .revisions(incoming), maxCount: PushCommitRange.limit, topoOrder: false)).count
            } else {
                behind = 0
            }
            truncated = commits.count > PushCommitRange.limit
            if truncated { commits.removeLast(commits.count - PushCommitRange.limit) }
            result = .success((commits, behind))
        } catch is CancellationError {
            return
        } catch let error as GitError {
            result = .failure(error)
        } catch {
            result = .failure(GitError(kind: .commandFailed, message: String(describing: error)))
        }
        guard generation == reloadGeneration, !Task.isCancelled else { return }
        switch result {
        case .success(let loaded):
            let previous = selection
            // Коммиты и база диапазона прежние — файлы не перечитываются, дерево не мигает.
            let unchanged = files.files != nil && filesError == nil
                && commits.map(\.id) == loaded.commits.map(\.id) && targetRefCommit == targetRef?.commit
            isTruncated = truncated
            commits = loaded.commits
            behindCount = loaded.behind
            targetExists = incoming != nil
            targetRefCommit = targetRef?.commit
            loadFailure = nil
            if case .commit(let id) = previous, !loaded.commits.contains(where: { $0.id == id }) { selection = .branch }
            if previous != selection || !unchanged {
                loadFiles(resetSelection: previous != selection || files.files == nil)
            }
        case .failure(let error):
            commits = []
            behindCount = 0
            loadFailure = GitFailureMessage(operation: Self.operationName, error: error)
        }
        isLoading = false
    }

    // MARK: - Выбор и файлы

    public func select(_ next: Selection) {
        guard next != selection else { return }
        if case .commit(let id) = next, !commits.contains(where: { $0.id == id }) { return }
        selection = next
        loadFiles(resetSelection: true)
    }

    private var diffTarget: DiffTarget? {
        switch selection {
        case .commit(let id): return .commit(id)
        case .branch:
            guard let range = rangeEnds else { return commits.first.map { .commit($0.id) } }
            return .range(base: range.base, head: range.head)
        }
    }

    /// Концы диапазона всей ветки: ветка назначения на remote, а у новой ветки — родитель самого
    /// старого исходящего коммита. `nil` — коммитов нет или базы нет (первый коммит репозитория).
    private var rangeEnds: (base: ObjectID, head: ObjectID)? {
        guard let head = commits.first?.id else { return nil }
        guard let base = targetRefCommit ?? commits.last?.parents.first else { return nil }
        return (base, head)
    }

    private func loadFiles(resetSelection: Bool) {
        filesTask?.cancel()
        filesGeneration += 1
        let generation = filesGeneration
        files.beginLoading(resetSelection: resetSelection)
        filesError = nil
        guard let target = diffTarget else {
            files.setFiles([])
            return
        }
        let reader = repository.reader
        filesTask = Task {
            do {
                let diffs = try await reader.diff(target, paths: [], contextLines: 0)
                guard generation == filesGeneration else { return }
                files.setFiles(diffs.map(CommitFile.init))
            } catch is CancellationError {
                return
            } catch {
                guard generation == filesGeneration else { return }
                filesError = error as? GitError ?? GitError(kind: .commandFailed, message: String(describing: error))
                files.setFiles([])
            }
        }
    }

    /// Вкладка диффа файла (коммит или вся ветка); `nil` — коммитов нет.
    public func diffTab(for path: RepoPath) -> DiffTab? {
        switch selection {
        case .commit(let id): return DiffTab(.commit(id), path: path, list: .push)
        case .branch:
            guard let head = commits.first?.id else { return nil }
            guard let range = rangeEnds else { return DiffTab(.commit(head), path: path, list: .push) }
            let oldPath = files.files?.first { $0.path == path }?.oldPath
            return DiffTab(
                .outgoing(base: range.base, head: range.head, count: commits.count), path: path, oldPath: oldPath,
                list: .push)
        }
    }

    /// Сосед файла вкладки `tab` в списке; `nil` — край списка или в окне выбраны другие коммиты.
    public func neighborFile(in tab: DiffTab, direction: DiffStepDirection) -> RepoPath? {
        diffTab(for: tab.path) == tab ? files.neighbor(of: tab.path, direction: direction) : nil
    }

    // MARK: - Push

    /// Push выбранной ветки в `remote/targetBranch`. `force` — `--force-with-lease`, только для
    /// ветки, не защищённой настройками.
    public func push(force: Bool = false) async {
        guard force ? canForcePush : canPush else { return }
        isPushing = true
        failure = nil
        defer { isPushing = false }
        let tags = settings.tags
        let options = PushOptions(
            remote: remote, refspec: "refs/heads/\(branchName):refs/heads/\(targetBranch)", setUpstream: !hasUpstream,
            forceWithLease: force, tags: tags.isEnabled && tags.mode == .all,
            followTags: tags.isEnabled && tags.mode == .currentBranch)
        let count = commits.count
        do {
            try await repository.push(options)
            isFinished = true
            onPushed(Self.notice(count: count, destination: destination))
        } catch is CancellationError {
            return
        } catch {
            failure = GitFailureMessage(operation: Self.operationName, error: error)
        }
    }

    public func dismissFailure() { failure = nil }

    // MARK: - Внутреннее

    private static var operationName: String {
        String(localized: "Push", table: "Core", comment: "Operation name in a failure title: push")
    }

    /// Ошибка модели (не git): текст и есть объяснение.
    private static func failure(_ message: String) -> GitFailureMessage {
        GitFailureMessage(operation: operationName, error: GitError(kind: .commandFailed, message: message))
    }

    static func notice(count: Int, destination: String) -> String {
        switch count {
        case 1: String(localized: "Pushed 1 commit to \(destination)", table: "Core", comment: "Notice; %@ is the upstream; exactly one commit")
        case 2...: String(localized: "Pushed \(count) commits to \(destination)", table: "Core", comment: "Notice; number of commits (plural), then the upstream")
        default: String(localized: "Pushed to \(destination)", table: "Core", comment: "Notice; %@ is the destination")
        }
    }
}
