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

    /// Копия с заменёнными привязками (пользовательская раскладка поверх пресета).
    public func overriding(_ changes: [CommandID: Shortcut]) -> Keymap {
        Keymap(bindings: bindings.merging(changes) { _, new in new })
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
        .closeWindow: .stroke("w", [.command]),  // вкладок редактора нет: ⌘W закрывает окно
        .undo: .stroke("z", [.command]),
        .redo: .stroke("z", [.command, .shift]),
        .cut: .stroke("x", [.command]),
        .copy: .stroke("c", [.command]),
        .paste: .stroke("v", [.command]),
        .selectAll: .stroke("a", [.command]),
        .findInFiles: .stroke("f", [.command, .shift]),
        .searchEverywhere: .doubleTap(.shift),
        .recentFiles: .stroke("e", [.command]),
        .projectToolWindow: .stroke("1", [.command]),
        .commitToolWindow: .stroke("0", [.command]),
        .findToolWindow: .stroke("3", [.command]),
        .gitToolWindow: .stroke("9", [.command]),
        .terminalToolWindow: .stroke(.function(12), [.option]),
        .commit: .stroke("k", [.command]),
        .push: .stroke("k", [.command, .shift]),
        .updateProject: .stroke("t", [.command]),
        .showDiff: .stroke("d", [.command]),
        .rollback: .stroke("z", [.command, .option]),
        .minimizeWindow: .stroke("m", [.command]),
    ])
}
