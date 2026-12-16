import Core
import FileSystem
import Git
import UI

/// Сборка Find in Files (Main): поиск по файлам проекта окна — ripgrep, если установлен,
/// иначе git grep; окружение — login-оболочки (PATH с Homebrew). В папке без git — поиск
/// по обходу каталога (.gitignore не применяется).
@MainActor
enum FindComposition {
    static func makeSearcher(_ context: ProjectContext) -> any TextSearching {
        guard context.repository != nil else { return DiskTextSearcher(root: context.root) }
        return ProjectTextSearcher(root: context.root, environment: .app)
    }
}
