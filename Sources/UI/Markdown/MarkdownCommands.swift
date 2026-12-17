import Core

extension CommandID {
    public static let markdownSource: CommandID = "markdownSource"
    public static let markdownSplit: CommandID = "markdownSplit"
    public static let markdownPreview: CommandID = "markdownPreview"
}

extension Command {
    /// View ▸ Markdown: Source / Split / Preview — доступны, пока выбрана вкладка Markdown-файла.
    public static var markdownViewCommands: [Command] {
        let modes: [(CommandID, MarkdownViewMode)] = [
            (.markdownSource, .source), (.markdownSplit, .split), (.markdownPreview, .preview),
        ]
        return modes.enumerated().map { index, entry in
            let (id, mode) = entry
            return .projectWindow(
                id, String(localized: "Markdown: \(mode.title)", table: "UIWorkspace", comment: "Menu command; %@ is a view mode"), MenuPlacement(.view, group: 1, order: 100 * (index + 1)),
                isEnabled: { $0.context.editor.selectedPath.map(MarkdownFile.matches) == true },
                perform: { $0.context.markdownViewMode.select(mode) })
        }
    }
}
