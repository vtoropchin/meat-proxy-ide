import AppKit

/// Подтверждение выхода (⌘Q) при открытых проектах. Решает ли спрашивать — `QuitPolicy` (Core);
/// флажок «Don't ask again» запоминает вызывающий (Main), здесь только диалог.
@MainActor
public enum QuitConfirmation {
    public struct Answer: Equatable {
        public var shouldQuit: Bool
        /// Флажок «Don't ask again» отмечен.
        public var suppressFutureAsks: Bool
    }

    /// Диалог без показа: тексты и кнопки проверяются тестами. Первая кнопка — Quit (по умолчанию).
    static func makeAlert(appName: String, projects: Int) -> NSAlert {
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = String(localized: "Quit \(appName)?", table: "UIWorkspace", comment: "Alert title; %@ is the app name")
        alert.informativeText = projects == 1
            ? String(localized: "1 open project will be closed. It reopens at the next launch.", table: "UIWorkspace", comment: "Alert text, exactly one project")
            : String(localized: "\(projects) open projects will be closed. They reopen at the next launch.", table: "UIWorkspace", comment: "Alert text; number of projects")
        alert.addButton(withTitle: String(localized: "Quit", table: "UIWorkspace", comment: "Button"))
        alert.addButton(withTitle: String(localized: "Cancel", table: "UIWorkspace", comment: "Button"))
        alert.showsSuppressionButton = true
        alert.suppressionButton?.title = String(localized: "Don't ask again", table: "UIWorkspace", comment: "Alert checkbox")
        return alert
    }

    public static func ask(appName: String, projects: Int) -> Answer {
        let alert = makeAlert(appName: appName, projects: projects)
        let response = alert.runModal()
        return Answer(
            shouldQuit: response == .alertFirstButtonReturn,
            suppressFutureAsks: alert.suppressionButton?.state == .on)
    }
}
