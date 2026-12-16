/// Проект — корень git-репозитория или папка без git, открытые в своём окне.
///
/// Путь абсолютный, в форме POSIX; нормализацию (корень репозитория, симлинки)
/// делают адаптеры `RepositoryLocator` и `FolderLocator`, а не эта модель.
public struct ProjectLocation: Hashable, Sendable {
    public let path: String

    public init(path: String) {
        self.path = path
    }

    /// Имя проекта для списка и заголовка окна: последний компонент пути.
    public var name: String {
        let components = path.split(separator: "/", omittingEmptySubsequences: true)
        return components.last.map(String.init) ?? path
    }
}
