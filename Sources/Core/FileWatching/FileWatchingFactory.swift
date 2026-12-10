/// Создание наблюдения для окна проекта. Реализация собирается в Main (FSEvents, git
/// check-ignore, чтение с диска) и передаётся в UI: UI не видит адаптеров.
public protocol FileWatchingFactory: Sendable {
    /// Монитор открытых файлов репозитория.
    @MainActor func makeOpenFilesMonitor(root: RepositoryRoot) -> OpenFilesMonitor
    /// Наблюдатель: обновляет `repository` и `openFiles`. Запуск — `start()`, остановка при
    /// закрытии окна — `stop()`.
    @MainActor func makeWatcher(repository: Repository, openFiles: OpenFilesMonitor?) -> WorkspaceWatcher
}
