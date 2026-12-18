import AppKit
import Core

extension CommandID {
    public static let branchesFetch: CommandID = "branchesFetch"
}

extension Command {
    /// Команды синхронизации окна проекта: Update Project (⌘T), Push… (⇧⌘K, окно Push Commits), Fetch.
    /// Заменяют заглушки `push` и `updateProject` из `CommandRegistry.standard`.
    public static var branchSyncCommands: [Command] {
        [
            sync(.updateProject, String(localized: "Update Project", table: "UIGit", comment: "Git menu item"), order: 300) { await $0.updateProject() },
            // Открывает окно Push Commits; в detached HEAD и без remote — сообщение и сигнал.
            sync(.push, String(localized: "Push…", table: "UIGit", comment: "Git menu item"), order: 200) {
                if !(await $0.push()) { NSSound.beep() }
            },
            sync(.branchesFetch, String(localized: "Fetch", table: "UIGit", comment: "Git menu item"), order: 400) { await $0.fetch() },
        ]
    }

    private static func sync(
        _ id: CommandID, _ title: String, order: Int, _ run: @escaping @MainActor (BranchesModel) async -> Void
    ) -> Command {
        .projectWindow(
            id, title, MenuPlacement(.git, group: 0, order: order),
            isEnabled: { $0.context.branches.map { !$0.isBusy } ?? false },
            perform: { window in
                guard let branches = window.context.branches else { return }
                Task { await run(branches) }
            })
    }
}
