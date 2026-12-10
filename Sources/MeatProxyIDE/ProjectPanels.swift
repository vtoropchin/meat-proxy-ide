import Core
import UI

/// Панели окна проекта. Единственное место регистрации: стандартные заглушки, поверх них —
/// настоящие панели задач (регистрация с тем же `PanelID` заменяет заглушку).
/// Каждая задача раскомментирует и правит только свою строку-слот ниже (слоты разделены
/// пустыми строками, чтобы параллельные ветки не конфликтовали); новая панель — новый слот.
@MainActor
enum ProjectPanels {
    static func registry() -> PanelRegistry {
        var registry = PanelRegistry.standard
        register(into: &registry)
        return registry
    }

    private static func register(into registry: inout PanelRegistry) {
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

        // Find in Files (снизу):
        // registry.register(.findPanel)

        // Редактор (центр):
        registry.setEditorArea { context in EditorAreaView.make(context: context) }
    }
}
