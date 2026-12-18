import Foundation

// Порты Core для работы с git. Реализация — модуль Git (адаптер git CLI), подключается в Main.
// Порты разделены по потребителям (ISP): панель коммита, diff-вьюер, лог, ветки, хостинги
// зависят только от нужного им среза. Полный набор — `GitClient`.
//
// Общие правила для всех методов:
// - вызываются с любого потока/актора, выполняются вне главного потока;
// - отмена задачи Swift останавливает процесс git и бросает `CancellationError`;
// - ошибки git — `GitError` с классифицированным `kind`.

/// Чтение состояния рабочего дерева.
public protocol RepositoryStatusReading: Sendable {
    /// `git status`: ветка, upstream, изменённые, неотслеживаемые и конфликтные файлы.
    func status() async throws -> WorkingTreeStatus
    /// Незавершённая операция: merge, rebase, cherry-pick, revert.
    func inProgressOperation() async throws -> InProgressOperation
}

/// Версия файла для чтения содержимого.
public enum FileVersion: Equatable, Sendable {
    case head
    case index
    case workingTree
    case commit(ObjectID)
}

/// Чтение изменений и содержимого файлов.
public protocol DiffReading: Sendable {
    /// Дифф по чанкам. `paths` пустой — все файлы. `contextLines` — строк контекста вокруг изменений.
    func diff(_ target: DiffTarget, paths: [RepoPath], contextLines: Int) async throws -> [FileDiff]
    /// Байты файла в указанной версии (для side-by-side). Нет файла в этой версии — `GitError`.
    func content(of path: RepoPath, at version: FileVersion) async throws -> [UInt8]
}

/// Чтение истории.
public protocol HistoryReading: Sendable {
    /// Коммиты с родителями; порядок — как в `git log` (с `topoOrder` — топологический).
    func log(_ query: LogQuery) async throws -> [Commit]
}

/// Чтение ссылок.
public protocol RefReading: Sendable {
    /// Локальные и remote-ветки, теги.
    func refs() async throws -> [Ref]
}

/// Чтение remote (хостинг определяется по их адресам).
public protocol RemoteReading: Sendable {
    func remotes() async throws -> [Remote]
}

/// Изменение индекса.
public protocol IndexWriting: Sendable {
    /// `git add`: целиком, включая неотслеживаемые и удалённые файлы.
    func stage(_ paths: [RepoPath]) async throws
    /// Убрать файлы из индекса, рабочее дерево не меняется.
    func unstage(_ paths: [RepoPath]) async throws
    /// Применить частичный патч к индексу (`git apply --cached`), см. `PatchBuilder`.
    func applyToIndex(_ patch: IndexPatch) async throws
    /// Откатить изменения рабочего дерева к индексу (Rollback). Неотслеживаемые файлы не трогает.
    func discardWorkingTreeChanges(_ paths: [RepoPath]) async throws
}

/// Коммит.
public protocol CommitWriting: Sendable {
    /// Коммит текущего индекса; хуки работают, если не `skipHooks`. Возвращает новый HEAD.
    func commit(message: String, options: CommitOptions) async throws -> ObjectID
    /// Коммит выбранных изменений (панель коммита) мимо индекса пользователя: дерево
    /// собирается во временном индексе от HEAD; в настоящем индексе после успеха меняются
    /// только записи `changes.paths` (= новый HEAD), при ошибке индекс не меняется.
    /// Возвращает новый HEAD. См. `CommitChangeSet`.
    func commit(_ changes: CommitChangeSet, message: String, options: CommitOptions) async throws -> ObjectID
}

/// Обмен с remote. Аутентификация — окружением пользователя (credential helper, ssh-agent),
/// для https запасной путь — токен хостинга (`RemoteCredentialProviding`, адаптер ставит
/// `GIT_ASKPASS`); интерактивных запросов нет: нехватка доступа — `GitError.Kind.authenticationFailed`.
public protocol RemoteSyncing: Sendable {
    func fetch(_ options: FetchOptions) async throws
    func pull(_ options: PullOptions) async throws
    func push(_ options: PushOptions) async throws
}

/// Ветки и многошаговые операции.
public protocol BranchOperating: Sendable {
    func checkout(_ target: CheckoutTarget) async throws
    func createBranch(_ name: String, startPoint: String?) async throws
    /// `force` — удалить неслитую ветку; без него неслитая — `GitError.Kind.branchNotFullyMerged`.
    func deleteBranch(_ name: String, force: Bool) async throws
    /// Переименовать локальную ветку (`git branch -m`); upstream сохраняется.
    func renameBranch(_ name: String, to newName: String) async throws
    /// Конфликты — `GitError.Kind.conflicts`, операция остаётся незавершённой.
    func merge(_ revision: String, options: MergeOptions) async throws
    /// Конфликты — `GitError.Kind.conflicts`, операция остаётся незавершённой.
    func rebase(onto revision: String) async throws
    /// Продолжить, прервать или пропустить шаг незавершённого merge/rebase.
    func control(_ operation: InProgressOperation, _ action: OperationControl) async throws
}

extension BranchOperating {
    /// Реализация по умолчанию — для тестовых фейков `GitClient`; адаптер Git её переопределяет.
    public func renameBranch(_ name: String, to newName: String) async throws {
        throw GitError(kind: .commandFailed, arguments: ["branch", "-m", name, newName], message: String(localized: "rename is not supported", table: "Core", comment: "Error: the git adapter lacks this operation"))
    }
}

/// Перенос изменений коммита на текущую ветку (действия лога).
public protocol CommitApplying: Sendable {
    /// `git cherry-pick`; `mainline` — номер родителя для merge-коммита (`-m`).
    /// Конфликты — `GitError.Kind.conflicts`, операция остаётся незавершённой.
    func cherryPick(_ commit: ObjectID, mainline: Int?) async throws
    /// `git revert` без редактора; `mainline` — номер родителя для merge-коммита (`-m`).
    /// Конфликты — `GitError.Kind.conflicts`, операция остаётся незавершённой.
    func revert(_ commit: ObjectID, mainline: Int?) async throws
}

/// Разрешение конфликтов незавершённой операции (панель конфликтов).
public protocol ConflictResolving: Sendable {
    /// Разрешить конфликтный файл; путь без конфликта — `GitError`.
    func resolveConflict(_ path: RepoPath, _ resolution: ConflictFileResolution) async throws
    /// Что за операция идёт: ветка, цель, применяемый коммит. Нет операции — `.none` без подробностей.
    func inProgressOperationDetails() async throws -> InProgressOperationDetails
}

extension ConflictResolving where Self: RepositoryStatusReading {
    /// Реализация по умолчанию — для тестовых фейков `GitClient`; адаптер Git её переопределяет.
    public func resolveConflict(_ path: RepoPath, _ resolution: ConflictFileResolution) async throws {
        throw GitError(kind: .commandFailed, arguments: ["resolve", path.rawValue], message: String(localized: "resolving conflicts is not supported", table: "Core", comment: "Error: the git adapter lacks this operation"))
    }

    public func inProgressOperationDetails() async throws -> InProgressOperationDetails {
        InProgressOperationDetails(operation: try await inProgressOperation())
    }
}

/// Чтение без изменения репозитория — то, что панели берут у `Repository.reader`.
public typealias RepositoryReading = RepositoryStatusReading & DiffReading & HistoryReading & RefReading
    & RemoteReading

/// Полный клиент git одного репозитория.
public typealias GitClient = RepositoryReading & IndexWriting & CommitWriting & RemoteSyncing & BranchOperating
    & CommitApplying & ConflictResolving & CommitRewriting

/// Поиск репозитория и создание клиента для него.
public protocol RepositoryLocating: Sendable {
    /// Корень рабочего дерева, содержащего `path`; не репозиторий — `GitError.Kind.notARepository`.
    func repositoryRoot(containing path: String) async throws -> RepositoryRoot
    func client(for root: RepositoryRoot) -> any GitClient
}
