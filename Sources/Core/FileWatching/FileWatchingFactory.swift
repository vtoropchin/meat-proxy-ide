/// Создание наблюдения для окна проекта. Реализация собирается в Main (FSEvents, git
/// check-ignore, чтение с диска) и передаётся в UI: UI не видит адаптеров.
public protocol FileWatchingFactory: Sendable {
    /// Монитор открытых файлов репозитория.
    @MainActor func makeOpenFilesMonitor(root: RepositoryRoot) -> OpenFilesMonitor
    /// Наблюдатель папки `root`: обновляет `repository` (если он есть) и `openFiles`; без
    /// репозитория нет ни правил игнорирования, ни служебных каталогов git. Запуск — `start()`,
    /// остановка при закрытии окна — `stop()`.
    @MainActor func makeWatcher(
        root: RepositoryRoot, repository: Repository?, openFiles: OpenFilesMonitor?
    ) -> WorkspaceWatcher
}
