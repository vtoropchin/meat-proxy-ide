/// Порты варианта использования `Workspace`. Реализации — во внешних модулях:
/// git-адаптеры в `Git`, хранилище в `Main`, окна в `UI`.

/// Находит корень git-репозитория, которому принадлежит папка.
public protocol RepositoryLocator: Sendable {
    /// Корень репозитория либо `nil`, если папка не в git-репозитории или недоступна.
    func repositoryRoot(containing path: String) async -> ProjectLocation?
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
    func showProjectWindow(for project: ProjectLocation)
    func focusProjectWindow(for project: ProjectLocation)
    func showWelcome(recent: [ProjectLocation])
    func hideWelcome()
    /// Идёт ли хотя бы одно клонирование (индикатор на Welcome).
    func showCloneProgress(_ inProgress: Bool)
    func showError(_ error: WorkspaceError)
}

public enum WorkspaceError: Error, Equatable, Sendable {
    /// Выбранная папка не лежит в git-репозитории.
    case notARepository(path: String)
    /// Из адреса не извлечь имя папки клона.
    case invalidCloneURL(String)
    /// `git clone` завершился ошибкой.
    case cloneFailed(url: String, message: String)
}
