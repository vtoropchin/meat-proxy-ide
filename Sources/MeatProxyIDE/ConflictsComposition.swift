import Foundation

/// Настройки панели конфликтов.
enum ConflictsComposition {
    /// Ключ UserDefaults: команда агента для «Ask Agent ▸ Run in Terminal».
    static let agentCommandKey = "conflicts.agentCommand"

    /// Команда агента; по умолчанию — `claude` (Claude Code). Задать другую:
    /// `defaults write <bundle id> conflicts.agentCommand "codex"`.
    @MainActor
    static func agentCommand() -> String {
        let value = UserDefaults.standard.string(forKey: agentCommandKey)?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let value, !value.isEmpty else { return "claude" }
        return value
    }
}
