/// Что делать на ⌘Q (и любом другом запросе выхода из приложения).
public enum QuitDecision: Equatable, Sendable {
    /// Выйти без вопросов.
    case quit
    /// Есть несохранённые правки: сначала обычный вопрос «Сохранить?» по окнам, второго вопроса нет.
    case askUnsaved
    /// Подтвердить выход: открыто `projects` окон проектов, они будут закрыты.
    case confirm(projects: Int)
}

/// Правило выхода из приложения.
///
/// - несохранённые правки — только вопрос о них (подтверждение выхода не добавляется);
/// - иначе при открытых проектах — подтверждение, если пользователь не отключил его;
/// - без открытых проектов (только Welcome) — выход без вопросов.
public enum QuitPolicy {
    public static func decide(
        hasUnsavedChanges: Bool, openProjects: Int, confirmationSuppressed: Bool
    ) -> QuitDecision {
        if hasUnsavedChanges { return .askUnsaved }
        guard openProjects > 0, !confirmationSuppressed else { return .quit }
        return .confirm(projects: openProjects)
    }
}
