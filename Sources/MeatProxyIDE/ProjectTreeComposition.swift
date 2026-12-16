import Core
import FileSystem
import Git
import UI

extension GitEnvironment {
    /// Окружение login-оболочки, общее для git-адаптеров приложения: читается один раз.
    static let app = GitEnvironment.loginShell()
}

/// Дерево проекта окна: каталоги с диска, правила игнорирования — git CLI (в папке без git — нет).
@MainActor
enum ProjectTreeComposition {
    static func makeTree(_ context: ProjectContext) -> ProjectTree {
        let root = context.root
        let ignore: any IgnoreChecking =
            context.repository == nil ? FolderWatchingRules() : GitRepositoryClient(root: root, environment: .app)
        return ProjectTree(root: root, listing: DiskDirectoryLister(), ignore: ignore)
    }
}
