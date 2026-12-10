import Core
import UI

/// Команды приложения: главное меню и keymap строятся из этого реестра. Единственное место
/// регистрации: стандартные команды и заглушки, поверх них — команды задач (регистрация
/// с тем же `CommandID` заменяет заглушку). Каждая задача правит только свой слот ниже и своё
/// поле в `Dependencies` (слоты и поля разделены пустыми строками, чтобы параллельные ветки
/// не конфликтовали). Конфликты сочетаний собранного реестра `CommandController` пишет в
/// журнал при старте и останавливает на них debug-сборку.
@MainActor
enum AppCommands {
    /// Объекты композиции, которые нужны командам. Функция добавляет своё поле в свой слот.
    struct Dependencies {
        // Хостинги:
        var hosting: HostingComposition

        // Терминал:

        // Редактор:

        // Дерево проекта:

        // Коммит:

        // Git log:

        // Diff:

        // Синхронизация (push, update):

        // Поиск:

        // Поиск файлов:
        var fileSearch: FileSearchController
    }

    static func registry(_ dependencies: Dependencies) -> CommandRegistry {
        var registry = CommandRegistry.standard
        register(into: &registry, dependencies)
        return registry
    }

    private static func register(into registry: inout CommandRegistry, _ dependencies: Dependencies) {
        // Хостинги (Git → Hosting Accounts…):
        registry.register(dependencies.hosting.accountsCommand)

        // Терминал (⌥F12 уже переключает панель Terminal):
        // registry.register(...)

        // Редактор (Recent Files ⌘E):
        // registry.register(...)

        // Дерево проекта (⌘1 уже переключает панель Project):
        // registry.register(...)

        // Коммит (⌘K, Rollback ⌥⌘Z):
        // registry.register(...)

        // Git log (⌘9 уже переключает панель Git):
        // registry.register(...)

        // Diff (⌘D):
        // registry.register(...)

        // Синхронизация (Push ⌘⇧K, Update Project ⌘T):
        // registry.register(...)

        // Поиск (Search Everywhere ⇧⇧, Find in Files ⌘⇧F):
        // registry.register(...)

        // Поиск файлов (Search Everywhere ⇧⇧, Go to File ⇧⌘O, Recent Files ⌘E):
        registry.register(dependencies.fileSearch.commands)
    }
}
