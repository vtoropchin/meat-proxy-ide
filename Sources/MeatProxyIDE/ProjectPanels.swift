import Core
import UI

/// Панели окна проекта. Единственное место регистрации: стандартные заглушки, поверх них —
/// настоящие панели задач (регистрация с тем же `PanelID` заменяет заглушку).
/// Каждая задача раскомментирует и правит только свою строку-слот ниже (слоты разделены
/// пустыми строками, чтобы параллельные ветки не конфликтовали); новая панель — новый слот.
@MainActor
enum ProjectPanels {
    /// Объекты композиции, которые нужны панелям. Задача добавляет своё поле в свой слот.
    struct Dependencies {
        // PR/MR:
        var pullRequests: PullRequestComposition
    }

    static func registry(_ dependencies: Dependencies) -> PanelRegistry {
        var registry = PanelRegistry.standard
        register(into: &registry, dependencies)
        return registry
    }

    private static func register(into registry: inout PanelRegistry, _ dependencies: Dependencies) {
        // Дерево проекта (слева):
        registry.register(.projectTree(makeTree: ProjectTreeComposition.makeTree))

        // Коммит (слева):
        registry.register(.commitPanel(historyStore: UserDefaultsCommitMessageHistoryStore()))

        // Терминал (снизу):
        registry.register(.terminalPanel(launch: TerminalComposition.launch(in:)))

        // Git log (снизу):
        registry.register(.gitLogPanel)

        // Конфликты merge/rebase (снизу); команда агента — настройка `conflicts.agentCommand`:
        registry.register(.conflictsPanel(agentCommand: ConflictsComposition.agentCommand))

        // Find in Files (снизу): ripgrep, если установлен, иначе git grep.
        registry.register(.findPanel(makeSearcher: FindComposition.makeSearcher))

        // PR/MR (слева):
        registry.register(dependencies.pullRequests.listPanel)

        // Usages (снизу): результаты Find Usages ⌥F7.
        registry.register(.usagesPanel)

        // Редактор (центр):
        registry.setEditorArea { context in EditorAreaView.make(context: context) }
    }
}
