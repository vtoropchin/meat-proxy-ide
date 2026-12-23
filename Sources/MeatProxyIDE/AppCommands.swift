import Foundation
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

        // PR/MR:
        var pullRequests: PullRequestComposition

        // Настройки:
        var settings: SettingsComposition

        // Поиск файлов:
        var fileSearch: FileSearchController

        // Браузеры:
        var browsers: [WebBrowser]
    }

    static func registry(_ dependencies: Dependencies) -> CommandRegistry {
        var registry = CommandRegistry.standard
        register(into: &registry, dependencies)
        return registry
    }

    private static func register(into registry: inout CommandRegistry, _ dependencies: Dependencies) {
        // Настройки (меню приложения ▸ Settings… ⌘,):
        registry.register(dependencies.settings.command)

        // Хостинги (Git → Remotes…):
        registry.register(dependencies.hosting.remotesCommand)

        // Терминал (⌥F12 уже переключает панель Terminal):
        registry.register(TerminalComposition.toggleCommand)

        // Редактор (Save All ⌘S, Find ⌘F, Replace ⌘R, Line/Column ⌘L; Recent Files ⌘E — в слоте «Поиск файлов»):
        registry.register(Command.editorCommands)
        // Markdown: View ▸ Markdown: Source / Split / Preview (без сочетаний).
        registry.register(Command.markdownViewCommands)
        // Окно схемы Mermaid: View ▸ Zoom In ⌘+, Zoom Out ⌘−.
        registry.register(Command.diagramCommands)

        // Дерево проекта (⌘1 уже переключает панель Project; Navigate ▸ Select Opened File ⌥F1):
        registry.register(Command.selectOpenedFile)
        // Файловые операции дерева (Refactor ▸ Copy… F5, Move… F6, Rename… ⇧F6; Edit ▸ Delete):
        registry.register(Command.projectTreeFileCommands)

        // Коммит (⌘K, Rollback ⌥⌘Z):
        registry.register(commitCommands)

        // Git log (⌘9 уже переключает панель Git):
        // registry.register(...)

        // Diff и Rollback (⌘D, ⌥⌘Z) — по цепочке ответчиков к панели коммита, дереву проекта, редактору:
        registry.register(Command.changeCommands)

        // Синхронизация (Push ⌘⇧K, Update Project ⌘T, Fetch); попап веток — в статус-баре:
        registry.register(Command.branchSyncCommands)

        // Поиск (Search Everywhere ⇧⇧, Find in Files ⌘⇧F):
        registry.register(Command.findInFilesCommand)

        // PR/MR (Git → Create Pull Request…):
        registry.register(dependencies.pullRequests.createCommand)

        // Git ▸ Initialize Git Repository (только папка без git):
        registry.register(Command.initializeRepository())

        // Конфликты (Git ▸ Resolve Conflicts…):
        registry.register(Command.conflictsResolve)

        // Поиск файлов (Search Everywhere ⇧⇧, Go to File ⇧⌘O, Recent Files ⌘E):
        registry.register(dependencies.fileSearch.commands)

        // Браузеры (View ▸ Open in Browser ▸ …, ⌥F2):
        registry.register(Command.openInBrowserCommands(dependencies.browsers))

        // Индекс символов (Navigate ▸ Go to Declaration ⌘B, Find Usages ⌥F7, Go to Symbol ⌥⌘O):
        registry.register(Command.symbolNavigationCommands)
    }
}

// Коммит: ⌘K и ⌥⌘K открывают панель коммита своего окна (`MainWindowController.showCommitPanel`
// и `commitAndPush` из `UI.Commit`); ⌘K заменяет стандартную команду по тому же ID.
extension CommandID {
    static let commitAndPush: CommandID = "commitAndPush"
}

extension AppCommands {
    fileprivate static var commitCommands: [Command] {
        let hasCommitPanel: @MainActor (MainWindowController) -> Bool = { $0.context.layout.zone(of: .commit) != nil }
        return [
            .projectWindow(
                .commit, String(localized: "Commit…", table: "Core", comment: "Git menu item"), MenuPlacement(.git, group: 0, order: 100),
                isEnabled: hasCommitPanel, perform: { $0.showCommitPanel(nil) }),
            Command(
                id: .commitAndPush, title: String(localized: "Commit and Push…", table: "Core", comment: "Git menu item"), menu: MenuPlacement(.git, group: 0, order: 150),
                shortcut: .stroke("k", [.command, .option]),
                isEnabled: { $0.projectWindow.map(hasCommitPanel) ?? false },
                perform: { $0.projectWindow?.commitAndPush(nil) }),
        ]
    }
}
