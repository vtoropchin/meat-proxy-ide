import Core
import FileSystem
import Foundation
import Git
import UI

/// Поиск файлов (⇧⇧, ⇧⌘O, ⌘E): список файлов — git ls-files окна, недавние — UserDefaults.
/// Один контроллер на приложение (попапы — по окну); его держат команды реестра.
@MainActor
enum FileSearchComposition {
    static func makeController() -> FileSearchController {
        FileSearchController(
            listing: { context -> any ProjectFileListing in
                guard context.repository != nil else { return DiskProjectFileListing(root: context.root) }
                return GitRepositoryClient(root: context.root, environment: .app)
            },
            store: UserDefaultsRecentFilesStore())
    }
}

/// Недавние файлы по проекту в UserDefaults: ключ `recentFiles:<корень>`, значение — массив путей.
struct UserDefaultsRecentFilesStore: RecentFilesStoring, @unchecked Sendable {
    // UserDefaults потокобезопасен; @unchecked — он не помечен Sendable.
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    static func key(for project: RepositoryRoot) -> String {
        "recentFiles:\(project.path)"
    }

    func load(for project: RepositoryRoot) -> RecentFiles {
        let paths = defaults.stringArray(forKey: Self.key(for: project)) ?? []
        return RecentFiles(paths: paths.map { RepoPath($0) })
    }

    func save(_ files: RecentFiles, for project: RepositoryRoot) {
        defaults.set(files.paths.map(\.rawValue), forKey: Self.key(for: project))
    }
}
