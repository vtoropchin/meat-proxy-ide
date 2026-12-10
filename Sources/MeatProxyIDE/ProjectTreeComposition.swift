import Core
import FileSystem
import Git
import UI

extension GitEnvironment {
    /// Окружение login-оболочки, общее для git-адаптеров приложения: читается один раз.
    static let app = GitEnvironment.loginShell()
}

/// Дерево проекта окна: каталоги с диска, правила игнорирования — git CLI.
@MainActor
enum ProjectTreeComposition {
    static func makeTree(_ context: ProjectContext) -> ProjectTree {
        let root = context.repository.root
        return ProjectTree(
            root: root, listing: DiskDirectoryLister(),
            ignore: GitRepositoryClient(root: root, environment: .app))
    }
}
