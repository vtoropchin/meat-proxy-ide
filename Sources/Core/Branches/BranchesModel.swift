import Foundation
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
        if let entry, entry.name == name { return String(localized: "Enter a new name", table: "Core", comment: "Branch rename validation") }
        return BranchName.problem(with: name, existing: BranchList(refs: repository.refs).local.map(\.name))
    }

    public func dismissFailure() { failure = nil }
    public func dismissNotice() { notice = nil }
    public func dismissUnmergedBranch() { unmergedBranch = nil }

    // MARK: - Операции с веткой

    /// Локальная — переключиться; remote — переключиться на одноимённую локальную, а если её
    /// нет — создать её от remote-ветки (upstream задаётся автоматически).
    public func checkout(_ entry: BranchEntry) async {
        await perform(String(localized: "Checkout", table: "Core", comment: "Operation name in a failure title: checkout"), activity: String(localized: "Checking out \(entry.name)…", table: "Core", comment: "Activity; %@ is the branch")) { repository in
            switch entry.kind {
            case .local:
                try await repository.checkout(.branch(entry.name))
                return String(localized: "Checked out \(entry.name)", table: "Core", comment: "Notice; %@ is the branch")
            case .remote:
                let (_, local) = try await Self.split(entry, repository)
                if BranchList(refs: repository.refs).localBranch(named: local) != nil {
                    try await repository.checkout(.branch(local))
                    return String(localized: "Checked out \(local)", table: "Core", comment: "Notice; %@ is the branch")
                }
                try await repository.checkout(.newBranch(local, startPoint: entry.name))
                return String(localized: "Checked out \(local) tracking \(entry.name)", table: "Core", comment: "Notice; local branch, then the tracked remote branch")
            }
        }
    }

    /// Новая ветка от `startPoint` (`nil` — от HEAD); `checkout` — сразу переключиться на неё.
    public func createBranch(_ name: String, from startPoint: BranchEntry? = nil, checkout: Bool = true) async {
        if let problem = problem(withNewName: name) {
            failure = GitFailureMessage(
                title: String(localized: "Cannot create branch", table: "Core", comment: "Alert title"), explanation: problem, details: "", kind: .commandFailed)
            return
        }
        // От remote-ветки — по коммиту: иначе git сделал бы её upstream новой ветки, и Push/Update
        // шли бы в чужую ветку (JetBrains тоже создаёт ветку без отслеживания).
        let start = startPoint.map { $0.isRemote ? $0.ref.commit.hex : $0.name }
        await perform(String(localized: "New branch", table: "Core", comment: "Operation name in a failure title: create a branch"), activity: String(localized: "Creating \(name)…", table: "Core", comment: "Activity; %@ is the new branch or request")) { repository in
            if checkout {
                try await repository.checkout(.newBranch(name, startPoint: start))
                return String(localized: "Created and checked out \(name)", table: "Core", comment: "Notice; %@ is the branch")
            }
            try await repository.createBranch(name, startPoint: start)
            return String(localized: "Created \(name)", table: "Core", comment: "Notice; %@ is the branch")
        }
    }

    public func rename(_ entry: BranchEntry, to newName: String) async {
        guard entry.kind == .local else { return }
        if let problem = problem(withNewName: newName, renaming: entry) {
            failure = GitFailureMessage(
                title: String(localized: "Cannot rename branch", table: "Core", comment: "Alert title"), explanation: problem, details: "", kind: .commandFailed)
            return
        }
        await perform(String(localized: "Rename", table: "Core", comment: "Operation name in a failure title: rename a branch"), activity: String(localized: "Renaming \(entry.name)…", table: "Core", comment: "Activity; %@ is the branch")) { repository in
            try await repository.renameBranch(entry.name, to: newName)
            return String(localized: "Renamed \(entry.name) to \(newName)", table: "Core", comment: "Notice; old and new branch names")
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
                    title: String(localized: "Cannot delete branch", table: "Core", comment: "Alert title"),
                    explanation: String(localized: "\(entry.name) is the current branch. Check out another branch first.", table: "Core", comment: "Alert text; %@ is the branch"),
                    details: "", kind: .commandFailed)
                return
            }
            let deleted = await perform(String(localized: "Delete", table: "Core", comment: "Operation name in a failure title: delete a branch"), activity: String(localized: "Deleting \(entry.name)…", table: "Core", comment: "Activity; %@ is the branch"), report: { $0 != .branchNotFullyMerged }) {
                repository in
                try await repository.deleteBranch(entry.name, force: force)
                return String(localized: "Deleted \(entry.name)", table: "Core", comment: "Notice; %@ is the branch")
            }
            if deleted == .branchNotFullyMerged { unmergedBranch = entry }
        case .remote:
            await perform(String(localized: "Delete", table: "Core", comment: "Operation name in a failure title: delete a branch"), activity: String(localized: "Deleting \(entry.name)…", table: "Core", comment: "Activity; %@ is the branch")) { repository in
                let (remote, local) = try await Self.split(entry, repository)
                try await repository.push(PushOptions(remote: remote, refspec: ":refs/heads/\(local)"))
                try await repository.fetch(FetchOptions(remote: remote))
                return String(localized: "Deleted \(entry.name)", table: "Core", comment: "Notice; %@ is the branch")
            }
        }
    }

    /// Слить ветку в текущую.
    public func mergeIntoCurrent(_ entry: BranchEntry) async {
        await perform(String(localized: "Merge", table: "Core", comment: "Operation name in a failure title: merge"), activity: String(localized: "Merging \(entry.name)…", table: "Core", comment: "Activity; %@ is the branch")) { repository in
            try await repository.merge(entry.name)
            return String(localized: "Merged \(entry.name) into \(repository.status?.branch.name ?? "HEAD")", table: "Core", comment: "Notice; merged branch, then the current branch")
        }
    }

    /// Перебазировать текущую ветку на `entry`.
    public func rebaseCurrent(onto entry: BranchEntry) async {
        await perform(String(localized: "Rebase", table: "Core", comment: "Operation name in a failure title: rebase"), activity: String(localized: "Rebasing onto \(entry.name)…", table: "Core", comment: "Activity; %@ is the branch")) { repository in
            try await repository.rebase(onto: entry.name)
            return String(localized: "Rebased \(repository.status?.branch.name ?? "HEAD") onto \(entry.name)", table: "Core", comment: "Notice; current branch, then the new base")
        }
    }

    // MARK: - Синхронизация

    /// Fetch всех remote.
    public func fetch() async {
        await perform(String(localized: "Fetch", table: "Core", comment: "Operation name in a failure title: fetch"), activity: String(localized: "Fetching…", table: "Core", comment: "Activity")) { repository in
            try await repository.fetch()
            return String(localized: "Fetched all remotes", table: "Core", comment: "Notice")
        }
    }

    /// Update Project (⌘T): fetch всех remote, затем merge upstream в текущую ветку.
    /// Без upstream или в detached HEAD — только fetch.
    public func updateProject() async {
        await perform(String(localized: "Update", table: "Core", comment: "Operation name in a failure title: update the project"), activity: String(localized: "Updating project…", table: "Core", comment: "Activity")) { repository in
            try await repository.fetch()
            guard let branch = repository.status?.branch, let name = branch.name, let upstream = branch.upstream else {
                return String(localized: "Fetched all remotes; the current branch has no upstream", table: "Core", comment: "Notice")
            }
            guard let behind = branch.behind else {
                return String(localized: "Fetched all remotes; upstream \(upstream) of \(name) is gone", table: "Core", comment: "Notice; upstream, then branch")
            }
            guard behind > 0 else { return String(localized: "\(name) is up to date with \(upstream)", table: "Core", comment: "Notice; branch, then upstream") }
            try await repository.pull(PullOptions(mode: .merge))
            return behind == 1
                ? String(localized: "Updated \(name) from \(upstream): 1 commit", table: "Core", comment: "Notice; branch, then upstream; exactly one commit")
                : String(localized: "Updated \(name) from \(upstream): \(behind) commits", table: "Core", comment: "Notice; branch, upstream, number of commits (plural)")
        }
    }

    /// Push (⇧⌘K) текущей ветки в upstream; без upstream — в `origin` (или единственный
    /// remote) с установкой upstream.
    public func push() async {
        await perform(String(localized: "Push", table: "Core", comment: "Operation name in a failure title: push"), activity: String(localized: "Pushing…", table: "Core", comment: "Activity")) { repository in
            if repository.status == nil { await repository.refresh() }
            guard let branch = repository.status?.branch, let name = branch.name else {
                throw GitError(kind: .commandFailed, message: String(localized: "HEAD is detached: check out a branch to push.", table: "Core", comment: "Push error"))
            }
            let remotes = try await repository.reader.remotes()
            if let upstream = branch.upstream, let remote = Self.remote(of: upstream, among: remotes) {
                let ahead = branch.ahead ?? 0
                if upstream == "\(remote)/\(name)" {
                    try await repository.push()
                    switch ahead {
                    case 1: return String(localized: "Pushed 1 commit to \(upstream)", table: "Core", comment: "Notice; %@ is the upstream; exactly one commit")
                    case 2...: return String(localized: "Pushed \(ahead) commits to \(upstream)", table: "Core", comment: "Notice; number of commits (plural), then the upstream")
                    default: return String(localized: "Pushed \(name) to \(upstream)", table: "Core", comment: "Notice; branch, then the destination")
                    }
                }
                // Upstream с другим именем (ветку переименовали): push.default=simple отказал бы,
                // а upstream=… отправил бы в чужую ветку — пушим одноимённую и переводим upstream на неё.
                try await repository.push(PushOptions(remote: remote, refspec: name, setUpstream: true))
                return String(localized: "Pushed \(name) to \(remote + "/" + name)", table: "Core", comment: "Notice; branch, then the destination")
            }
            guard let remote = remotes.first(where: { $0.name == "origin" }) ?? remotes.first else {
                throw GitError(kind: .commandFailed, message: String(localized: "The repository has no remotes. Add one with git remote add.", table: "Core", comment: "Error: no remotes configured"))
            }
            try await repository.push(PushOptions(remote: remote.name, refspec: name, setUpstream: true))
            return String(localized: "Pushed \(name) to \(remote.name + "/" + name)", table: "Core", comment: "Notice; branch, then the destination")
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
