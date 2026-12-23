import Core

extension CommandID {
    public static let markdownSource: CommandID = "markdownSource"
    public static let markdownSplit: CommandID = "markdownSplit"
    public static let markdownPreview: CommandID = "markdownPreview"
    public static let diagramZoomIn: CommandID = "diagramZoomIn"
    public static let diagramZoomOut: CommandID = "diagramZoomOut"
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

    /// View ▸ Zoom In / Zoom Out — доступны, пока ключевое окно — окно схемы.
    public static var diagramCommands: [Command] {
        [
            Command(
                spec: CommandSpec(
                    id: .diagramZoomIn, title: String(localized: "Zoom In", table: "UIWorkspace", comment: "Menu command"),
                    menu: MenuPlacement(.view, group: 2, order: 100), defaultShortcut: .stroke("+", [.command])),
                action: .responder(#selector(DiagramWindowController.diagramZoomIn(_:)))),
            Command(
                spec: CommandSpec(
                    id: .diagramZoomOut, title: String(localized: "Zoom Out", table: "UIWorkspace", comment: "Menu command"),
                    menu: MenuPlacement(.view, group: 2, order: 200), defaultShortcut: .stroke("-", [.command])),
                action: .responder(#selector(DiagramWindowController.diagramZoomOut(_:)))),
        ]
    }
}
