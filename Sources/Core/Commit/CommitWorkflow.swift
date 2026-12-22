import Foundation
import Observation

/// Итог последней операции панели коммита — для строки состояния панели.
public enum CommitOutcome: Equatable, Sendable {
    case committed(ObjectID)
    /// Коммит создан по Commit and Push: push выполняет окно Push Commits, его открывает панель.
    case committedForPush(ObjectID)
    case rolledBack(count: Int)
    case failed(message: String)
}

/// Что делает Rollback с выбранными файлами: вернуть их к HEAD.
///
/// - изменения в индексе снимаются (`unstage`), включая исходный путь переименования;
/// - файлы, которые есть в HEAD, восстанавливаются в рабочем дереве (`restore --worktree`);
/// - добавленный в индекс файл только снимается с индекса и остаётся на диске неотслеживаемым;
/// - неотслеживаемые файлы и конфликты не трогаются.
public struct RollbackPlan: Equatable, Sendable {
    public var unstage: [RepoPath]
    public var restore: [RepoPath]

    public init(entries: [StatusEntry]) {
        var unstage: [RepoPath] = []
        var restore: [RepoPath] = []
        for entry in entries {
            guard let status = CommitFileStatus(entry), status != .untracked, status != .conflicted else { continue }
            if entry.index != nil {
                unstage.append(entry.path)
                if let original = entry.originalPath { unstage.append(original) }
            }
            switch entry.index {
            case .added?, .copied?:
                break
            case .renamed?:
                if let original = entry.originalPath { restore.append(original) }
            default:
                restore.append(entry.path)
            }
        }
        self.unstage = unstage
        self.restore = restore
    }

    public var isEmpty: Bool { unstage.isEmpty && restore.isEmpty }
}

/// Вариант использования панели коммита: дерево изменений, флажки файлов и строк,
/// сообщение с историей, amend, Commit / Commit and Push (после коммита панель открывает окно Push Commits), Rollback.
///
/// Staging скрыт: коммит берёт выбранное из рабочего дерева через временный индекс
/// (`Repository.commit(_:message:options:)`), индекс пользователя не портится.
/// Состояние репозитория приходит из `Repository`; панель вызывает `sync()` при изменении
/// `repository.revision` (FSEvents, фокус окна, свои операции).
///
/// Несохранённые правки редактора git не видны: как в PhpStorm, перед показом панели по ⌘K
/// (`saveAndRefresh()`) и перед коммитом они записываются на диск (`saveOpenFiles`).
/// Не сохранился файл — коммит не создаётся (git увидел бы старое содержимое с диска),
/// `outcome` — `.failed("Could not save …; commit cancelled")`.
@MainActor
@Observable
public final class CommitWorkflow {
    public let repository: Repository

    /// Список изменённых файлов по группам: выделение, дерево или плоский вид — как у коммита в Git log.
    public let files: CommitFileListState
    public private(set) var inclusion = CommitInclusion()
    public var message: String = ""
    public private(set) var amend = false
    public private(set) var history: CommitMessageHistory
    public private(set) var isBusy = false
    public private(set) var outcome: CommitOutcome?

    @ObservationIgnored private let historyStore: any CommitMessageHistoryStore
    /// Записать на диск несохранённые правки редактора (Main/UI подставляют `EditorSession.saveAllFailures`);
    /// результат — пути, которые сохранить не удалось (пусто — всё записано).
    @ObservationIgnored private let saveOpenFiles: @MainActor () async -> [RepoPath]
    @ObservationIgnored private var syncedRevision = -1
    /// Сообщение, подставленное при включении amend: снимается при выключении, если не правилось.
    @ObservationIgnored private var amendPrefill: String?

    public init(
        repository: Repository, historyStore: any CommitMessageHistoryStore,
        fileListMode: CommitFileListViewModeModel? = nil,
        saveOpenFiles: @escaping @MainActor () async -> [RepoPath] = { [] }
    ) {
        self.repository = repository
        self.historyStore = historyStore
        self.saveOpenFiles = saveOpenFiles
        files = CommitFileListState(mode: fileListMode ?? CommitFileListViewModeModel())
        history = CommitMessageHistory(messages: historyStore.loadMessages(for: repository.root))
        sync()
    }

    /// Привести дерево и выбор к текущему снимку репозитория (дёшево, если снимок тот же).
    public func sync() {
        guard let status = repository.status, repository.revision != syncedRevision else { return }
        syncedRevision = repository.revision
        let sections = ChangeSections.build(from: status)
        if files.files == nil || sections != files.sections { files.setSections(sections) }
        var next = inclusion
        next.update(with: status)
        if next != inclusion { inclusion = next }
    }

    /// Записать несохранённые правки редактора и перечитать состояние: файлы, изменённые только
    /// в буфере, попадают в дерево. Во время коммита, отката или другого сохранения ничего не делает;
    /// пока идёт сохранение, панель занята (`isBusy`), и `commit` не стартует параллельно.
    /// Не сохранился файл — `outcome` = `.failed`, дерево всё равно перечитывается.
    public func saveAndRefresh() async {
        guard !isBusy else { return }
        isBusy = true
        defer { isBusy = false }
        let failed = await saveOpenFiles()
        if !failed.isEmpty { outcome = .failed(message: Self.saveFailureMessage(failed, cancelsCommit: false)) }
        await repository.refresh()
        sync()
    }

    static func saveFailureMessage(_ failed: [RepoPath], cancelsCommit: Bool) -> String {
        let files = failed.map(\.rawValue).joined(separator: ", ")
        return cancelsCommit
            ? String(localized: "Could not save \(files); commit cancelled", table: "Core", comment: "Save before commit failed; %@ is a file list")
            : String(localized: "Could not save \(files)", table: "Core", comment: "Save failed; %@ is a file list")
    }

    // MARK: Выбор

    /// Флажок строки списка: файл или все файлы каталога и группы (конфликты не выбираются).
    public func state(of row: CommitFileRow.ID) -> SelectionState {
        inclusion.state(of: files.files(in: [row]))
    }

    /// Щелчок по флажку или пробел: всё включённое выключается, иначе включается целиком.
    public func toggle(_ rows: Set<CommitFileRow.ID>) {
        inclusion.toggle(files.files(in: rows))
    }

    public func setIncluded(_ paths: [RepoPath], _ included: Bool) {
        inclusion.set(paths, included: included)
    }

    /// Показать локальные изменения файла можно: он изменён и не в конфликте.
    public func hasLocalDiff(_ path: RepoPath) -> Bool {
        guard let entry = repository.status?.entries.first(where: { $0.path == path }) else { return false }
        return entry.kind != .ignored && !entry.isConflicted
    }

    /// Выбор строк из diff-вьюера.
    public func applyDiffSelection(_ scope: DiffCommitScope, document: DiffDocument?, for path: RepoPath) {
        inclusion.apply(scope, document: document, for: path)
    }

    /// Дифф файла перечитан: частичный выбор переводится на новый документ. Исчезли снятые блоки —
    /// файл выбран целиком, исчезли выбранные — выключен. Во время коммита выбор перечитывает он сам.
    public func diffReloaded(_ document: DiffDocument, for path: RepoPath) {
        guard !isBusy, let change = inclusion.partial[path], change.document != document else { return }
        inclusion.refreshPartial(path, with: document)
    }

    public var includedCount: Int { inclusion.included.count }

    // MARK: Сообщение и amend

    public func useHistoryMessage(_ text: String) {
        message = text
    }

    /// Включить amend: пустое сообщение заполняется сообщением последнего коммита.
    public func setAmend(_ on: Bool) async {
        guard on != amend else { return }
        amend = on
        if on {
            guard CommitMessageHistory.isBlank(message), let last = try? await lastCommitMessage() else { return }
            // Пока читали лог, пользователь мог начать писать или выключить amend.
            guard amend, CommitMessageHistory.isBlank(message) else { return }
            message = last
            amendPrefill = last
        } else {
            if let prefill = amendPrefill, message == prefill { message = "" }
            amendPrefill = nil
        }
    }

    private func lastCommitMessage() async throws -> String? {
        guard let commit = try await repository.reader.log(LogQuery(maxCount: 1, topoOrder: false)).first else {
            return nil
        }
        return commit.body.isEmpty ? commit.subject : commit.subject + "\n\n" + commit.body
    }

    // MARK: Commit

    /// Можно ли нажать Commit: есть сообщение и выбор (amend без выбора правит сообщение),
    /// и ничто не мешает (`blockedReason`).
    public var canCommit: Bool {
        !isBusy && repository.status != nil && !CommitMessageHistory.isBlank(message)
            && (amend || !inclusion.isEmpty) && blockedReason == nil
    }

    /// Почему коммит сейчас невозможен; `nil` — возможен.
    ///
    /// - Неразрешённые конфликты: временный индекс их не видит, и git создал бы коммит
    ///   (при merge — merge-коммит) без разрешения.
    /// - Merge, cherry-pick, revert: коммит идёт через настоящий индекс (там результат
    ///   операции), поэтому выбор строк невозможен — только файлы целиком.
    public var blockedReason: String? {
        guard let status = repository.status else { return nil }
        if !status.conflicted.isEmpty { return String(localized: "Resolve merge conflicts before committing", table: "Core", comment: "Reason why commit is blocked") }
        if Self.commitsThroughIndex(repository.operation), !inclusion.partial.isEmpty {
            return String(localized: "Selected lines cannot be committed while a merge, cherry-pick or revert is in progress", table: "Core", comment: "Reason why commit is blocked")
        }
        return nil
    }

    /// Операции, чей коммит должен включить результат из индекса пользователя (MERGE_HEAD и т.п.).
    static func commitsThroughIndex(_ operation: InProgressOperation) -> Bool {
        switch operation {
        case .merge, .cherryPick, .revert: true
        case .none, .rebase: false
        }
    }

    /// Commit или Commit and Push выбранного: при `push` результат — `.committedForPush`, а сам push
    /// выполняет окно Push Commits. Ошибка — в `outcome`.
    public func commit(push: Bool) async {
        guard canCommit else { return }
        isBusy = true
        defer { isBusy = false }
        outcome = nil
        let commitMessage = message

        let id: ObjectID
        do {
            // Правки в буфере редактора входят в коммит наравне с правками на диске.
            // Не сохранилось — git увидит старое содержимое с диска: коммитить нельзя.
            let unsaved = await saveOpenFiles()
            guard unsaved.isEmpty else {
                await repository.refresh()
                sync()
                outcome = .failed(message: Self.saveFailureMessage(unsaved, cancelsCommit: true))
                return
            }
            await repository.refresh()
            sync()
            try await refreshPartialSelections()
            guard let status = repository.status else { return }
            let changes = try inclusion.changeSet(for: status)
            guard !changes.isEmpty || amend else {
                outcome = .failed(message: String(localized: "Nothing selected to commit", table: "Core", comment: "Commit error"))
                return
            }
            guard blockedReason == nil else {
                outcome = .failed(message: blockedReason ?? "")
                return
            }
            let options = CommitOptions(amend: amend)
            if Self.commitsThroughIndex(repository.operation) {
                // Завершение merge/cherry-pick/revert: выбранные файлы добавляются к результату
                // операции в индексе пользователя, коммитится весь индекс (как `git commit`).
                if !changes.paths.isEmpty { try await repository.stage(changes.paths) }
                id = try await repository.commit(message: commitMessage, options: options)
            } else {
                id = try await repository.commit(changes, message: commitMessage, options: options)
            }
        } catch {
            sync()
            outcome = .failed(message: Self.describe(error))
            return
        }

        history.record(commitMessage)
        historyStore.saveMessages(history.messages, for: repository.root)
        if message == commitMessage { message = "" }
        amend = false
        amendPrefill = nil
        sync()

        outcome = push ? .committedForPush(id) : .committed(id)
    }

    /// Перечитать дифф файлов с частичным выбором: коммит берёт выбранные строки из
    /// текущего содержимого, а не из того, что было на диске при выборе.
    private func refreshPartialSelections() async throws {
        for path in inclusion.partial.keys.sorted() {
            switch try await DiffLoader.load(.workingTree(path), using: repository.reader) {
            case .document(let document): inclusion.refreshPartial(path, with: document)
            case .identical: inclusion.refreshPartial(path, with: nil)
            }
        }
    }

    // MARK: Rollback

    /// Файлы из `paths`, которые Rollback действительно вернёт к HEAD (без неотслеживаемых
    /// и конфликтов) — для подтверждения.
    public func rollbackCandidates(_ paths: [RepoPath]) -> [RepoPath] {
        rollbackEntries(paths).map(\.path)
    }

    private func rollbackEntries(_ paths: [RepoPath]) -> [StatusEntry] {
        RollbackChanges.entries(for: paths, in: repository.status)
    }

    /// Вернуть файлы к HEAD (подтверждение — у вью). Неотслеживаемые не трогаются.
    public func rollback(_ paths: [RepoPath]) async {
        guard !isBusy else { return }
        let entries = rollbackEntries(paths)
        guard !RollbackPlan(entries: entries).isEmpty else { return }
        isBusy = true
        defer { isBusy = false }
        do {
            try await RollbackChanges.perform(entries, in: repository)
            outcome = .rolledBack(count: entries.count)
        } catch {
            outcome = .failed(message: Self.describe(error))
        }
        sync()
    }

    static func describe(_ error: any Error) -> String {
        switch error {
        case let error as GitError:
            let text = error.message.isEmpty ? String(localized: "git \(error.arguments.first ?? "") failed", table: "Core", comment: "Commit error without git output; %@ is the git subcommand") : error.message
            return text
        case let error as PatchBuilder.Failure:
            return String(localized: "Cannot commit selected lines: \(String(describing: error))", table: "Core", comment: "Commit error; %@ is the technical reason")
        default:
            return String(describing: error)
        }
    }
}
