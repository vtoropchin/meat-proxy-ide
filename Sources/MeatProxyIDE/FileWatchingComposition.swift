import Core
import FileSystem
import Git

/// Наблюдение за файлами для окна проекта: FSEvents + правила .gitignore из git CLI +
/// чтение с диска. Окно проекта получает его как порт `FileWatchingFactory`.
struct LiveFileWatchingFactory: FileWatchingFactory {
    let environment: GitEnvironment

    @MainActor
    func makeOpenFilesMonitor(root: RepositoryRoot) -> OpenFilesMonitor {
        OpenFilesMonitor(root: root, reader: DiskFileReader())
    }

    @MainActor
    func makeWatcher(repository: Repository, openFiles: OpenFilesMonitor?) -> WorkspaceWatcher {
        WorkspaceWatcher(
            root: repository.root, watching: FSEventsWatcher(),
            ignore: GitRepositoryClient(root: repository.root, environment: environment),
            repository: repository, openFiles: openFiles)
    }
}
