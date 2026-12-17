import AppKit
import Core
import SwiftUI

/// Окно Settings, одно на приложение. Владелец (Main) создаёт контроллер один раз и показывает его
/// повторно. Смена языка спрашивает о перезапуске листом окна; сам перезапуск делает Main.
@MainActor
public final class SettingsWindowController: NSWindowController {
    private let appName: String
    private let restart: @MainActor () -> Void

    public init(appName: String, model: LanguageSettingsModel, restart: @escaping @MainActor () -> Void) {
        self.appName = appName
        self.restart = restart
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 460, height: 200),
            styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.title = String(localized: "Settings", table: "Settings", comment: "Settings window title")
        window.backgroundColor = .theme(.windowBackground)
        super.init(window: window)
        window.contentView = NSHostingView(
            rootView: SettingsView(model: model) { [weak self] in self?.askToRestart() })
        window.center()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Показать окно поверх остальных.
    public func present() {
        NSApp.activate()
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
    }

    /// Диалог без показа: тексты и кнопки проверяются тестами. Первая кнопка — перезапуск.
    static func makeRestartAlert(appName: String) -> NSAlert {
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = String(
            localized: "Restart to change the language?", table: "Settings", comment: "Alert title")
        alert.informativeText = String(
            localized: "The new language is applied after \(appName) restarts.", table: "Settings",
            comment: "Alert text; %@ is the app name")
        alert.addButton(withTitle: String(localized: "Restart Now", table: "Settings", comment: "Alert button"))
        alert.addButton(withTitle: String(localized: "Later", table: "Settings", comment: "Alert button"))
        return alert
    }

    private func askToRestart() {
        guard let window, window.attachedSheet == nil else { return }
        let restart = restart
        Self.makeRestartAlert(appName: appName).beginSheetModal(for: window) { response in
            guard response == .alertFirstButtonReturn else { return }
            // Выход — после того как лист закрылся.
            Task { @MainActor in restart() }
        }
    }
}

struct SettingsView: View {
    let model: LanguageSettingsModel
    let onRestartNeeded: () -> Void

    var body: some View {
        TabView {
            Tab(String(localized: "General", table: "Settings", comment: "Settings tab"), systemImage: "gearshape") {
                GeneralSettingsView(model: model, onRestartNeeded: onRestartNeeded)
            }
        }
        .frame(width: 460, height: 200)
    }
}

struct GeneralSettingsView: View {
    let model: LanguageSettingsModel
    let onRestartNeeded: () -> Void

    var body: some View {
        Form {
            Picker(selection: selection) {
                ForEach(AppLanguage.allCases, id: \.self) { language in
                    label(for: language).tag(language)
                }
            } label: {
                Text("Language", tableName: "Settings", comment: "Picker of the interface language")
            }
        }
        .formStyle(.grouped)
    }

    private var selection: Binding<AppLanguage> {
        Binding(get: { model.selection }, set: { if model.select($0) { onRestartNeeded() } })
    }

    /// Названия языков — на самих языках, они не переводятся.
    private func label(for language: AppLanguage) -> Text {
        switch language {
        case .system: Text("System", tableName: "Settings", comment: "Language option: follow macOS")
        case .english: Text(verbatim: "English")
        case .russian: Text(verbatim: "Русский")
        }
    }
}

extension CommandID {
    public static let settings: CommandID = "settings"
}

extension Command {
    /// «Settings…» ⌘, — первый пункт меню приложения.
    public static func settings(_ open: @escaping @MainActor () -> Void) -> Command {
        Command(
            id: .settings,
            title: String(localized: "Settings…", table: "Settings", comment: "App menu item"),
            menu: MenuPlacement(.app, group: -1, order: 100), shortcut: .stroke(",", [.command])
        ) { _ in open() }
    }
}
