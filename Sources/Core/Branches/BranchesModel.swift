import Observation

/// Попап веток и синхронизация с remote (как Git Branches в JetBrains): список веток,
/// checkout, создание, переименование, удаление, merge в текущую, rebase текущей,
/// fetch, Update Project (⌘T), Push (⇧⌘K).
///
/// Одна модель на окно проекта: команды меню и статус-бар видят одно и то же состояние.
/// Одновременно идёт одна операция; результат — `notice` (успех) или `failure` (диалог).
/// Записи в репозиторий идут через `Repository`, поэтому после каждой снимок перечитывается.
@MainActor
@Observable
public final class BranchesModel {
    public let repository: Repository

    /// Строка поиска попапа.
    public var filter = ""
    /// Раскрытие папок веток, выбранное пользователем (`BranchTreeRow.id` → развёрнута).
    /// Живёт с моделью окна, между запусками не хранится.
    public private(set) var folderExpansion: [String: Bool] = [:]
    /// Название идущей операции («Pushing…»); `nil` — операций нет.
    public private(set) var activity: String?
    /// Сообщение об успехе последней операции.
    public private(set) var notice: String?
    /// Ошибка последней операции — показывается диалогом.
    public private(set) var failure: GitFailureMessage?
    /// Ветка не слита и не удалилась: диалог предлагает удалить принудительно.
    public private(set) var unmergedBranch: BranchEntry?

    public init(repository: Repository) {
        self.repository = repository
    }

    /// Ветки с учётом фильтра.
    public var list: BranchList { BranchList(refs: repository.refs, filter: filter) }
    /// Ветки попапа деревом папок: секции с видимыми строками.
    public var sections: [BranchTreeSection] {
        BranchTreeSection.sections(refs: repository.refs, filter: filter, expansion: folderExpansion)
    }
    /// Идёт поиск: папки развёрнуты принудительно.
    public var isFiltering: Bool { !BranchList.needle(filter).isEmpty }
    public func setFolder(_ id: String, expanded: Bool) { folderExpansion[id] = expanded }
    /// Текущая ветка; `nil` — detached HEAD или состояние ещё не прочитано.
    public var currentBranch: String? { repository.status?.branch.name }
    public var isBusy: Bool { activity != nil }

    /// Причина, по которой имя новой (или переименованной) ветки не подходит; `nil` — подходит.
    public func problem(withNewName name: String, renaming entry: BranchEntry? = nil) -> String? {
        if let entry, entry.name == name { return "Enter a new name" }
        return BranchName.problem(with: name, existing: BranchList(refs: repository.refs).local.map(\.name))
    }

    public func dismissFailure() { failure = nil }
    public func dismissNotice() { notice = nil }
    public func dismissUnmergedBranch() { unmergedBranch = nil }

    // MARK: - Операции с веткой

    /// Локальная — переключиться; remote — переключиться на одноимённую локальную, а если её
    /// нет — создать её от remote-ветки (upstream задаётся автоматически).
    public func checkout(_ entry: BranchEntry) async {
        await perform("Checkout", activity: "Checking out \(entry.name)…") { repository in
            switch entry.kind {
            case .local:
                try await repository.checkout(.branch(entry.name))
                return "Checked out \(entry.name)"
            case .remote:
                let (_, local) = try await Self.split(entry, repository)
                if BranchList(refs: repository.refs).localBranch(named: local) != nil {
                    try await repository.checkout(.branch(local))
                    return "Checked out \(local)"
                }
                try await repository.checkout(.newBranch(local, startPoint: entry.name))
                return "Checked out \(local) tracking \(entry.name)"
            }
        }
    }

    /// Новая ветка от `startPoint` (`nil` — от HEAD); `checkout` — сразу переключиться на неё.
    public func createBranch(_ name: String, from startPoint: BranchEntry? = nil, checkout: Bool = true) async {
        if let problem = problem(withNewName: name) {
            failure = GitFailureMessage(
                title: "Cannot create branch", explanation: problem, details: "", kind: .commandFailed)
            return
        }
        // От remote-ветки — по коммиту: иначе git сделал бы её upstream новой ветки, и Push/Update
        // шли бы в чужую ветку (JetBrains тоже создаёт ветку без отслеживания).
        let start = startPoint.map { $0.isRemote ? $0.ref.commit.hex : $0.name }
        await perform("New branch", activity: "Creating \(name)…") { repository in
            if checkout {
                try await repository.checkout(.newBranch(name, startPoint: start))
                return "Created and checked out \(name)"
            }
            try await repository.createBranch(name, startPoint: start)
            return "Created \(name)"
        }
    }

    public func rename(_ entry: BranchEntry, to newName: String) async {
        guard entry.kind == .local else { return }
        if let problem = problem(withNewName: newName, renaming: entry) {
            failure = GitFailureMessage(
                title: "Cannot rename branch", explanation: problem, details: "", kind: .commandFailed)
            return
        }
        await perform("Rename", activity: "Renaming \(entry.name)…") { repository in
            try await repository.renameBranch(entry.name, to: newName)
            return "Renamed \(entry.name) to \(newName)"
        }
    }

    /// Локальная — `git branch -d` (`force` — `-D`); неслитая без `force` — `unmergedBranch`.
    /// Remote — удаление ветки на remote (`git push <remote> --delete`).
    public func delete(_ entry: BranchEntry, force: Bool = false) async {
        unmergedBranch = nil
        switch entry.kind {
        case .local:
            guard !entry.isCurrent else {
                failure = GitFailureMessage(
                    title: "Cannot delete branch",
                    explanation: "\(entry.name) is the current branch. Check out another branch first.",
                    details: "", kind: .commandFailed)
                return
            }
            let deleted = await perform("Delete", activity: "Deleting \(entry.name)…", report: { $0 != .branchNotFullyMerged }) {
                repository in
                try await repository.deleteBranch(entry.name, force: force)
                return "Deleted \(entry.name)"
            }
            if deleted == .branchNotFullyMerged { unmergedBranch = entry }
        case .remote:
            await perform("Delete", activity: "Deleting \(entry.name)…") { repository in
                let (remote, local) = try await Self.split(entry, repository)
                try await repository.push(PushOptions(remote: remote, refspec: ":refs/heads/\(local)"))
                try await repository.fetch(FetchOptions(remote: remote))
                return "Deleted \(entry.name)"
            }
        }
    }

    /// Слить ветку в текущую.
    public func mergeIntoCurrent(_ entry: BranchEntry) async {
        await perform("Merge", activity: "Merging \(entry.name)…") { repository in
            try await repository.merge(entry.name)
            return "Merged \(entry.name) into \(repository.status?.branch.name ?? "HEAD")"
        }
    }

    /// Перебазировать текущую ветку на `entry`.
    public func rebaseCurrent(onto entry: BranchEntry) async {
        await perform("Rebase", activity: "Rebasing onto \(entry.name)…") { repository in
            try await repository.rebase(onto: entry.name)
            return "Rebased \(repository.status?.branch.name ?? "HEAD") onto \(entry.name)"
        }
    }

    // MARK: - Синхронизация

    /// Fetch всех remote.
    public func fetch() async {
        await perform("Fetch", activity: "Fetching…") { repository in
            try await repository.fetch()
            return "Fetched all remotes"
        }
    }

    /// Update Project (⌘T): fetch всех remote, затем merge upstream в текущую ветку.
    /// Без upstream или в detached HEAD — только fetch.
    public func updateProject() async {
        await perform("Update", activity: "Updating project…") { repository in
            try await repository.fetch()
            guard let branch = repository.status?.branch, let name = branch.name, let upstream = branch.upstream else {
                return "Fetched all remotes; the current branch has no upstream"
            }
            guard let behind = branch.behind else {
                return "Fetched all remotes; upstream \(upstream) of \(name) is gone"
            }
            guard behind > 0 else { return "\(name) is up to date with \(upstream)" }
            try await repository.pull(PullOptions(mode: .merge))
            return "Updated \(name) from \(upstream): \(behind) commit\(behind == 1 ? "" : "s")"
        }
    }

    /// Push (⇧⌘K) текущей ветки в upstream; без upstream — в `origin` (или единственный
    /// remote) с установкой upstream.
    public func push() async {
        await perform("Push", activity: "Pushing…") { repository in
            if repository.status == nil { await repository.refresh() }
            guard let branch = repository.status?.branch, let name = branch.name else {
                throw GitError(kind: .commandFailed, message: "HEAD is detached: check out a branch to push.")
            }
            let remotes = try await repository.reader.remotes()
            if let upstream = branch.upstream, let remote = Self.remote(of: upstream, among: remotes) {
                let ahead = branch.ahead ?? 0
                if upstream == "\(remote)/\(name)" {
                    try await repository.push()
                    return ahead > 0
                        ? "Pushed \(ahead) commit\(ahead == 1 ? "" : "s") to \(upstream)" : "Pushed \(name) to \(upstream)"
                }
                // Upstream с другим именем (ветку переименовали): push.default=simple отказал бы,
                // а upstream=… отправил бы в чужую ветку — пушим одноимённую и переводим upstream на неё.
                try await repository.push(PushOptions(remote: remote, refspec: name, setUpstream: true))
                return "Pushed \(name) to \(remote)/\(name)"
            }
            guard let remote = remotes.first(where: { $0.name == "origin" }) ?? remotes.first else {
                throw GitError(kind: .commandFailed, message: "The repository has no remotes. Add one with git remote add.")
            }
            try await repository.push(PushOptions(remote: remote.name, refspec: name, setUpstream: true))
            return "Pushed \(name) to \(remote.name)/\(name)"
        }
    }

    // MARK: - Внутреннее

    /// Remote из `refs/remotes/<remote>/<branch>`-имени (`origin/main`): самое длинное имя remote,
    /// за которым идёт `/` (имя remote может содержать `/`).
    nonisolated static func remote(of name: String, among remotes: [Remote]) -> String? {
        remotes.map(\.name).filter { name.hasPrefix($0 + "/") }.max { $0.count < $1.count }
    }

    /// Remote и имя ветки на нём для remote-ветки; список в попапе делит имя по первому `/`,
    /// для операций берутся настоящие имена remote.
    private static func split(_ entry: BranchEntry, _ repository: Repository) async throws -> (remote: String, branch: String) {
        let remotes = try await repository.reader.remotes()
        guard let remote = remote(of: entry.name, among: remotes) else {
            guard case .remote(let guessed) = entry.kind else { return ("", entry.name) }
            return (guessed, entry.localName)
        }
        return (remote, String(entry.name.dropFirst(remote.count + 1)))
    }

    /// Выполнить операцию, если другой не идёт. Возвращает `nil` при успехе (или отказе из-за
    /// занятости/отмены), иначе вид ошибки. `report` решает, показывать ли ошибку диалогом.
    @discardableResult
    private func perform(
        _ operation: String, activity label: String, report: (GitError.Kind) -> Bool = { _ in true },
        _ body: @MainActor (Repository) async throws -> String
    ) async -> GitError.Kind? {
        guard activity == nil else { return nil }
        activity = label
        notice = nil
        failure = nil
        defer { activity = nil }
        do {
            notice = try await body(repository)
            return nil
        } catch is CancellationError {
            return nil
        } catch {
            let message = GitFailureMessage(operation: operation, error: error)
            if report(message.kind) { failure = message }
            return message.kind
        }
    }
}
