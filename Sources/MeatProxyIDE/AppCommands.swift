import Core
import UI

/// Команды приложения: главное меню и keymap строятся из этого реестра. Единственное место
/// регистрации: стандартные команды и заглушки, поверх них — команды задач (регистрация
/// с тем же `CommandID` заменяет заглушку). Каждая задача добавляет и правит только свой
/// слот ниже (слоты разделены пустыми строками, чтобы параллельные ветки не конфликтовали).
@MainActor
enum AppCommands {
    static func registry(hosting: HostingComposition) -> CommandRegistry {
        var registry = CommandRegistry.standard
        register(into: &registry, hosting: hosting)
        return registry
    }

    private static func register(into registry: inout CommandRegistry, hosting: HostingComposition) {
        // Хостинги (Git → Hosting Accounts…):
        registry.register(hosting.accountsCommand)

        // Коммит (⌘K, Rollback ⌥⌘Z):
        // registry.register(...)

        // Push, Update Project (⌘⇧K, ⌘T):
        // registry.register(...)

        // Diff (⌘D):
        // registry.register(...)

        // Search Everywhere, Recent Files (⇧⇧, ⌘E):
        // registry.register(...)

        // Терминал:
        // registry.register(...)
    }
}
