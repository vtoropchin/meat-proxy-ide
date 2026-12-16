/// Порты варианта использования `Workspace`. Реализации — во внешних модулях:
/// git-адаптеры в `Git`, хранилище в `Main`, окна в `UI`.

/// Находит корень git-репозитория, которому принадлежит папка.
public protocol RepositoryLocator: Sendable {
    /// Корень репозитория либо `nil`, если папка не в рабочем дереве git, недоступна или git
    /// не установлен. Ошибка — git есть, но не смог ответить (чужой владелец, битый репозиторий):
    /// такая папка не должна молча открыться как папка без git.
    func repositoryRoot(containing path: String) async throws(RepositoryLookupFailure) -> ProjectLocation?
}

public struct RepositoryLookupFailure: Error, Equatable, Sendable {
    public let message: String

    public init(message: String) {
        self.message = message
    }
}

/// Находит папку на диске: проект без git открывается как есть.
public protocol FolderLocator: Sendable {
    /// Папка `path` с разрешёнными симлинками (FSEvents сообщает разрешённые пути) либо `nil`,
    /// если папки нет, это не папка или она недоступна.
    func folder(at path: String) async -> ProjectLocation?
}

/// Создаёт git-репозиторий в папке (`git init`).
public protocol RepositoryInitializer: Sendable {
    func initializeRepository(at project: ProjectLocation) async throws(RepositoryInitFailure)
}

public struct RepositoryInitFailure: Error, Equatable, Sendable {
    public let message: String

    public init(message: String) {
        self.message = message
    }
}

/// Клонирует удалённый репозиторий.
public protocol RepositoryCloner: Sendable {
    /// Клонирует `remoteURL` в `destination` (папки ещё нет). Ошибка — с текстом для человека.
    func clone(remoteURL: String, into destination: ProjectLocation) async throws(CloneFailure)
}

public struct CloneFailure: Error, Equatable, Sendable {
    public let message: String

    public init(message: String) {
        self.message = message
    }
}

/// Состояние рабочего пространства между запусками: недавние и открытые проекты.
@MainActor
public protocol WorkspaceStore: AnyObject {
    func loadRecent() -> [ProjectLocation]
    func saveRecent(_ projects: [ProjectLocation])
    func loadOpen() -> [ProjectLocation]
    func saveOpen(_ projects: [ProjectLocation])
}

/// Выход варианта использования: окна и сообщения. Реализует UI.
@MainActor
public protocol WorkspacePresenter: AnyObject {
    /// `hasRepository`: `false` — папка без git, окно работает в режиме «папка».
    func showProjectWindow(for project: ProjectLocation, hasRepository: Bool)
    /// Записать несохранённые правки окна перед `git init`, после которого окно пересоздаётся.
    /// `false` — записать нельзя (ошибка записи, конфликт с диском): presenter сам сообщает причину.
    func prepareToInitializeRepository(for project: ProjectLocation) async -> Bool
    /// Заменить окно проекта окном с git той же папки (после `git init`), сохранив вкладки.
    func replaceProjectWindow(for project: ProjectLocation) async
    func focusProjectWindow(for project: ProjectLocation)
    func showWelcome(recent: [ProjectLocation])
    func hideWelcome()
    /// Идёт ли хотя бы одно клонирование (индикатор на Welcome).
    func showCloneProgress(_ inProgress: Bool)
    func showError(_ error: WorkspaceError)
}

public enum WorkspaceError: Error, Equatable, Sendable {
    /// Выбранной папки нет на диске (или это не папка, или она недоступна).
    case folderNotFound(path: String)
    /// git не смог определить, репозиторий ли папка.
    case repositoryLookupFailed(path: String, message: String)
    /// `git init` не создал репозиторий в папке проекта.
    case initFailed(path: String, message: String)
    /// Из адреса не извлечь имя папки клона.
    case invalidCloneURL(String)
    /// `git clone` завершился ошибкой.
    case cloneFailed(url: String, message: String)
}
