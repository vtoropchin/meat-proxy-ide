import Core
import Git
import UI

/// Сборка Find in Files (Main): поиск по файлам проекта окна — ripgrep, если установлен,
/// иначе git grep; окружение — login-оболочки (PATH с Homebrew).
@MainActor
enum FindComposition {
    static func makeSearcher(_ context: ProjectContext) -> any TextSearching {
        ProjectTextSearcher(root: context.repository.root, environment: .app)
    }
}
