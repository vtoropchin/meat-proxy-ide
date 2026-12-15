/// Несколько команд с одним сочетанием: сработает только одна, это ошибка регистрации.
public struct ShortcutConflict: Hashable, Sendable {
    public let shortcut: Shortcut
    /// Команды по возрастанию ID.
    public let commands: [CommandID]

    public init(shortcut: Shortcut, commands: [CommandID]) {
        self.shortcut = shortcut
        self.commands = commands.sorted()
    }
}

/// Раскладка клавиш: сочетание для каждой команды по её ID. Отделена от команд, как keymap
/// JetBrains от actions: команду регистрирует функция, сочетание задаёт раскладка.
public struct Keymap: Hashable, Sendable {
    public private(set) var bindings: [CommandID: Shortcut]

    public init(bindings: [CommandID: Shortcut]) {
        self.bindings = bindings
    }

    public func shortcut(for command: CommandID) -> Shortcut? {
        bindings[command]
    }

    /// Сочетания, назначенные нескольким командам; по возрастанию первой команды.
    public var conflicts: [ShortcutConflict] {
        Self.conflicts(in: bindings)
    }

    static func conflicts(in bindings: [CommandID: Shortcut]) -> [ShortcutConflict] {
        Dictionary(grouping: bindings, by: \.value)
            .filter { $0.value.count > 1 }
            .map { ShortcutConflict(shortcut: $0.key, commands: $0.value.map(\.key)) }
            .sorted { $0.commands.lexicographicallyPrecedes($1.commands) }
    }

    /// Раскладка JetBrains IDE «macOS» для команд MVP.
    public static let jetBrainsMacOS = Keymap(bindings: [
        .hideApp: .stroke("h", [.command]),
        .quit: .stroke("q", [.command]),
        .openProject: .stroke("o", [.command]),  // в JetBrains ⌘O — Go to Class, его в MVP нет
        .closeTab: .stroke("w", [.command]),  // вкладка в окне проекта; в остальных окнах — окно
        .closeProject: .stroke("w", [.command, .shift]),
        .undo: .stroke("z", [.command]),
        .redo: .stroke("z", [.command, .shift]),
        .cut: .stroke("x", [.command]),
        .copy: .stroke("c", [.command]),
        .paste: .stroke("v", [.command]),
        .selectAll: .stroke("a", [.command]),
        .findInFiles: .stroke("f", [.command, .shift]),
        .searchEverywhere: .doubleTap(.shift),
        .recentFiles: .stroke("e", [.command]),
        .selectOpenedFile: .stroke(.function(1), [.option]),
        .projectToolWindow: .stroke("1", [.command]),
        .commitToolWindow: .stroke("0", [.command]),
        .findToolWindow: .stroke("3", [.command]),
        .gitToolWindow: .stroke("9", [.command]),
        .terminalToolWindow: .stroke(.function(12), [.option]),
        .commit: .stroke("k", [.command]),
        .push: .stroke("k", [.command, .shift]),
        .updateProject: .stroke("t", [.command]),
        .showDiff: .stroke("d", [.command]),
        .openInDefaultBrowser: .stroke(.function(2), [.option]),
        .rollback: .stroke("z", [.command, .option]),
        .minimizeWindow: .stroke("m", [.command]),
    ])
}
