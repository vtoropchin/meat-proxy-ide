import Core

extension CommandID {
    public static let initializeRepository: CommandID = "initializeRepository"
}

extension Command {
    /// Git ▸ Initialize Git Repository: `git init` в папке окна; доступна только без git.
    /// - Parameter run: по умолчанию — `WindowManager.initializeRepository`; подменяется в тестах.
    public static func initializeRepository(
        run: @escaping @MainActor (CommandContext, ProjectLocation) -> Void = { context, project in
            context.windows?.initializeRepository(for: project)
        }
    ) -> Command {
        Command(
            id: .initializeRepository, title: String(localized: "Initialize Git Repository", table: "UIWorkspace", comment: "Menu command"),
            menu: MenuPlacement(.git, group: 9, order: 200),
            isEnabled: { $0.projectWindow.map { $0.context.repository == nil } ?? false },
            perform: { context in
                guard let window = context.projectWindow, window.context.repository == nil else { return }
                run(context, window.project)
            })
    }
}
