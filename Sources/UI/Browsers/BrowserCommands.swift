import Core

extension Command {
    /// Название подменю «Open in Browser» (меню View и дерево проекта).
    static let openInBrowserTitle = String(localized: "Open in Browser", table: "UIWorkspace", comment: "Submenu title")

    /// View ▸ Open in Browser ▸ Default Browser (⌥F2) и по пункту на каждый браузер из
    /// `browsers`; доступны, пока выбрана вкладка HTML-файла.
    public static func openInBrowserCommands(_ browsers: [WebBrowser]) -> [Command] {
        func command(_ id: CommandID, _ title: String, order: Int, _ browser: WebBrowser?) -> Command {
            .projectWindow(
                id, title, MenuPlacement(.view, group: 2, order: order, submenu: openInBrowserTitle),
                isEnabled: { $0.context.editor.selectedPath.map(HTMLFile.matches) == true },
                perform: { window in
                    guard let path = window.context.editor.selectedPath else { return }
                    window.context.openInBrowser([path], in: browser)
                })
        }
        return [command(.openInDefaultBrowser, String(localized: "Default Browser", table: "UIWorkspace", comment: "Menu item"), order: 100, nil)]
            + browsers.enumerated().map { index, browser in
                command(CommandID(rawValue: "openInBrowser.\(browser.id)"), browser.name, order: 200 + index, browser)
            }
    }
}
