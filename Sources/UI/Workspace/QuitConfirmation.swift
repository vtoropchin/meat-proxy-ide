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
        alert.messageText = "Quit \(appName)?"
        alert.informativeText = projects == 1
            ? "1 open project will be closed. It reopens at the next launch."
            : "\(projects) open projects will be closed. They reopen at the next launch."
        alert.addButton(withTitle: "Quit")
        alert.addButton(withTitle: "Cancel")
        alert.showsSuppressionButton = true
        alert.suppressionButton?.title = "Don't ask again"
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
