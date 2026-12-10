/// Ошибка набора команд, которую показывает проверка при сборке меню и тесты.
public enum CommandIssue: Hashable, Sendable {
    /// Одно сочетание у нескольких зарегистрированных команд.
    case conflict(ShortcutConflict)
    /// Обычное нажатие у команды вне меню. Правило приложения: нажатия доставляет только главное
    /// меню (так сочетание всегда видно пользователю), поэтому такое сочетание не сработает.
    case strokeOutsideMenu(CommandID)
    /// Несуществующая клавиша (F40, строка из нескольких символов).
    case invalidShortcut(CommandID)
}

/// Команда с итоговым сочетанием.
public struct ResolvedCommand: Hashable, Sendable {
    public let spec: CommandSpec
    public let shortcut: Shortcut?

    public var id: CommandID { spec.id }
}

/// Меню верхнего уровня: группы команд, между группами — разделители.
public struct MenuSection: Hashable, Sendable {
    public let menu: MenuID
    public let groups: [[ResolvedCommand]]
}

/// Набор зарегистрированных команд вместе с keymap: итоговые сочетания, структура меню
/// и ошибки регистрации. Строится заново при сборке меню; правил вне этого типа нет.
public struct CommandCatalog: Sendable {
    public let commands: [ResolvedCommand]

    /// `specs` с повторяющимся ID — последняя регистрация побеждает (как в реестре).
    public init(specs: [CommandSpec], keymap: Keymap) {
        var byID: [CommandID: CommandSpec] = [:]
        specs.forEach { byID[$0.id] = $0 }
        commands = byID.values
            .map { ResolvedCommand(spec: $0, shortcut: keymap.shortcut(for: $0.id) ?? $0.defaultShortcut) }
            .sorted { $0.id < $1.id }
    }

    public func command(for id: CommandID) -> ResolvedCommand? {
        commands.first { $0.id == id }
    }

    public func shortcut(for id: CommandID) -> Shortcut? {
        command(for: id)?.shortcut
    }

    /// Команда, назначенная двойному нажатию модификатора.
    public func command(forDoubleTap key: ModifierKey) -> ResolvedCommand? {
        commands.first { $0.shortcut == .doubleTap(key) }
    }

    /// Меню в порядке строки меню; внутри — группы по номеру, команды по `order`, затем по ID.
    public var menus: [MenuSection] {
        let placed = commands.compactMap { command in command.spec.menu.map { (placement: $0, command: command) } }
        return Dictionary(grouping: placed, by: \.placement.menu)
            .sorted { $0.key.sortKey < $1.key.sortKey }
            .map { menu, entries in
                let groups = Dictionary(grouping: entries, by: \.placement.group)
                    .sorted { $0.key < $1.key }
                    .map { _, items in
                        items.sorted { ($0.placement.order, $0.command.id.rawValue) < ($1.placement.order, $1.command.id.rawValue) }
                            .map(\.command)
                    }
                return MenuSection(menu: menu, groups: groups)
            }
    }

    /// Ошибки регистрации: недопустимые клавиши, нажатия вне меню, конфликты.
    public var issues: [CommandIssue] {
        var issues: [CommandIssue] = []
        for command in commands {
            guard let shortcut = command.shortcut else { continue }
            if !shortcut.isValid {
                issues.append(.invalidShortcut(command.id))
            } else if case .stroke = shortcut, command.spec.menu == nil {
                issues.append(.strokeOutsideMenu(command.id))
            }
        }
        let bindings = Dictionary(uniqueKeysWithValues: commands.compactMap { command in
            command.shortcut.map { (command.id, $0) }
        })
        issues += Keymap.conflicts(in: bindings).map(CommandIssue.conflict)
        return issues
    }
}
