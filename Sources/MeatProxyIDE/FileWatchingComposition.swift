import Core
import FileSystem
import Git

/// Наблюдение за файлами для окна проекта: FSEvents + правила .gitignore и раскладка
/// служебных каталогов из git CLI + чтение с диска. Окно проекта получает его как порт
/// `FileWatchingFactory`.
struct LiveFileWatchingFactory: FileWatchingFactory {
    let environment: GitEnvironment

    @MainActor
    func makeOpenFilesMonitor(root: RepositoryRoot) -> OpenFilesMonitor {
        OpenFilesMonitor(root: root, reader: DiskFileReader())
    }

    @MainActor
    func makeWatcher(root: RepositoryRoot, repository: Repository?, openFiles: OpenFilesMonitor?) -> WorkspaceWatcher {
        guard let repository else {
            let rules = FolderWatchingRules()
            return WorkspaceWatcher(
                root: root, watching: FSEventsWatcher(), ignore: rules, layout: rules, openFiles: openFiles)
        }
        let git = GitRepositoryClient(root: root, environment: environment)
        return WorkspaceWatcher(
            root: root, watching: FSEventsWatcher(), ignore: git, layout: git,
            repository: repository, openFiles: openFiles)
    }
}
