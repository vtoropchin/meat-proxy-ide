import Core

extension CommandID {
    public static let branchesFetch: CommandID = "branchesFetch"
}

extension Command {
    /// Команды синхронизации окна проекта: Update Project (⌘T), Push (⇧⌘K), Fetch.
    /// Заменяют заглушки `push` и `updateProject` из `CommandRegistry.standard`.
    public static var branchSyncCommands: [Command] {
        [
            sync(.updateProject, "Update Project", order: 300) { await $0.updateProject() },
            sync(.push, "Push", order: 200) { await $0.push() },
            sync(.branchesFetch, "Fetch", order: 400) { await $0.fetch() },
        ]
    }

    private static func sync(
        _ id: CommandID, _ title: String, order: Int, _ run: @escaping @MainActor (BranchesModel) async -> Void
    ) -> Command {
        .projectWindow(
            id, title, MenuPlacement(.git, group: 0, order: order),
            isEnabled: { !$0.context.branches.isBusy },
            perform: { window in
                let branches = window.context.branches
                Task { await run(branches) }
            })
    }
}
