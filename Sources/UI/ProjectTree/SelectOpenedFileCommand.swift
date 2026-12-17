import Core

extension Command {
    /// Navigate ▸ Select Opened File (⌥F1): найти файл выбранной вкладки в дереве проекта.
    /// Недоступна без вкладок и без панели Project в окне.
    public static var selectOpenedFile: Command {
        .projectWindow(
            .selectOpenedFile, String(localized: "Select Opened File", table: "UIWorkspace", comment: "Command"), MenuPlacement(.navigate, group: 1, order: 100),
            isEnabled: { $0.context.selectOpenedFilePath != nil },
            perform: { $0.context.selectOpenedFile() })
    }
}
