import Core

/// Текст подсказки кнопки без видимого названия: «Название» либо «Название (сочетание)».
/// Сочетание берётся из keymap по умолчанию (`Keymap.jetBrainsMacOS`), так что подсказка не
/// расходится с меню; у действия без сочетания — только название. Правила — `docs/panels.md`.
enum ButtonTooltip {
    /// Название и сочетание команды `command` (если у неё оно есть).
    static func text(_ title: String, command: CommandID? = nil) -> String {
        guard let command, let shortcut = Keymap.jetBrainsMacOS.shortcut(for: command) else { return title }
        return "\(title) (\(shortcut.displayText))"
    }

    /// Команда открытия окна инструментов (⌘1, ⌘0, ⌘3, ⌘9, ⌥F12) — для кнопок полосы инструментов.
    /// Те же панели и ID, что у `Command.toggleToolWindow` в `CommandRegistry.standard`.
    static func toolWindowCommand(for panel: PanelID) -> CommandID? {
        switch panel {
        case .project: .projectToolWindow
        case .commit: .commitToolWindow
        case .find: .findToolWindow
        case .gitLog: .gitToolWindow
        case .terminal: .terminalToolWindow
        default: nil
        }
    }

    /// Подсказка кнопки панели на полосе инструментов: «Commit (⌘0)».
    static func toolWindow(_ descriptor: PanelDescriptor) -> String {
        text(descriptor.title, command: toolWindowCommand(for: descriptor.id))
    }
}
