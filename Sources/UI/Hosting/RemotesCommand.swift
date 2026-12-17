import AppKit
import Core

extension CommandID {
    /// Окно Remotes (бывшее «Hosting Accounts»; ID сохранён для keymap и настроек).
    public static let hostingAccounts: CommandID = "hostingAccounts"
}

extension Command {
    /// Git ▸ Remotes…: окно remote текущего окна проекта. Без окна проекта пункт недоступен.
    /// - Parameter open: показать окно для контекста проекта и его окна (Main собирает модель).
    public static func remotes(open: @escaping @MainActor (ProjectContext, NSWindow?) -> Void) -> Command {
        projectWindow(
            .hostingAccounts, String(localized: "Remotes…", table: "UIGit", comment: "Git menu item"), MenuPlacement(.git, group: 9, order: 100),
            isEnabled: { $0.context.repository != nil },
            perform: { open($0.context, $0.window) })
    }
}
