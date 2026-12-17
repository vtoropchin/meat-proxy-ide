import AppKit
import Core

// Команды редактора для реестра команд (docs/commands.md). Регистрирует Main в слоте
// «Редактор» `AppCommands`. Сочетания — keymap JetBrains macOS: ⌘S Save All, ⌘F Find,
// ⌘R Replace, ⌘L Line/Column.

extension CommandID {
    public static let editorSaveAll: CommandID = "editorSaveAll"
    public static let editorFind: CommandID = "editorFind"
    public static let editorReplace: CommandID = "editorReplace"
    public static let editorGoToLine: CommandID = "editorGoToLine"
}

extension Command {
    /// Save All сохраняет вкладки окна проекта, где бы ни был фокус; Find, Replace и
    /// Line/Column — действия цепочки ответчиков: доступны, только пока фокус в тексте вкладки.
    public static var editorCommands: [Command] {
        [
            Command(
                spec: CommandSpec(
                    id: .editorSaveAll, title: String(localized: "Save All", table: "UIWorkspace", comment: "Menu command"), menu: MenuPlacement(.file, group: 1, order: 100),
                    defaultShortcut: .stroke("s", [.command])),
                action: .perform(
                    isEnabled: { $0.projectWindow?.context.editor.hasUnsavedChanges ?? false },
                    run: { context in
                        guard let editor = context.projectWindow?.context.editor else { return }
                        Task { await editor.saveAll() }
                    })),
            responder(
                .editorFind, String(localized: "Find…", table: "UIWorkspace", comment: "Menu command"), MenuPlacement(.edit, group: 2, order: 10), shortcut: .stroke("f", [.command]),
                #selector(EditorPane.editorFind(_:))),
            responder(
                .editorReplace, String(localized: "Replace…", table: "UIWorkspace", comment: "Menu command"), MenuPlacement(.edit, group: 2, order: 20), shortcut: .stroke("r", [.command]),
                #selector(EditorPane.editorReplace(_:))),
            responder(
                .editorGoToLine, String(localized: "Line/Column…", table: "UIWorkspace", comment: "Menu command"), MenuPlacement(.navigate, group: 1, order: 100),
                shortcut: .stroke("l", [.command]), #selector(EditorPane.editorGoToLine(_:))),
        ]
    }

    private static func responder(
        _ id: CommandID, _ title: String, _ menu: MenuPlacement, shortcut: Shortcut, _ selector: Selector
    ) -> Command {
        Command(spec: CommandSpec(id: id, title: title, menu: menu, defaultShortcut: shortcut), action: .responder(selector))
    }
}
