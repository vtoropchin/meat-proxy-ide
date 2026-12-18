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
            contentRect: NSRect(x: 0, y: 0, width: 680, height: 420),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        // Заголовок нужен меню Window; виден — заголовок раздела справа, как в System Settings.
        window.title = String(localized: "Settings", table: "Settings", comment: "Settings window title")
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.contentMinSize = NSSize(width: 620, height: 360)
        window.setFrameAutosaveName("SettingsWindow")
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

/// Раздел окна Settings: строка боковой панели с иконкой и его настройки справа.
/// Новый раздел — случай здесь и его вью в `SettingsView.detail`.
enum SettingsSection: String, CaseIterable, Identifiable {
    case general

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: String(localized: "General", table: "Settings", comment: "Settings section")
        }
    }

    /// SF Symbol иконки раздела.
    var systemImage: String {
        switch self {
        case .general: "gearshape.fill"
        }
    }

    /// Цвет плашки под иконкой, как в System Settings.
    var tint: Color {
        switch self {
        case .general: SettingsIconPalette.gray
        }
    }
}

/// Как System Settings: слева разделы с иконками, справа настройки выбранного раздела.
struct SettingsView: View {
    let model: LanguageSettingsModel
    let onRestartNeeded: () -> Void
    @State private var selection: SettingsSection? = .general

    var body: some View {
        NavigationSplitView {
            List(SettingsSection.allCases, selection: $selection) { section in
                SettingsSidebarRow(section: section).tag(section)
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 180, ideal: 200, max: 260)
            .toolbar(removing: .sidebarToggle)
        } detail: {
            detail(for: selection ?? .general)
        }
        .frame(minWidth: 620, minHeight: 360)
    }

    @ViewBuilder
    private func detail(for section: SettingsSection) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(section.title)
                .font(.title2.weight(.semibold))
                .padding(.horizontal, 20)
                .padding(.top, 16)
            switch section {
            case .general: GeneralSettingsView(model: model, onRestartNeeded: onRestartNeeded)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

/// Строка раздела: белая иконка на цветной скруглённой плашке и название.
struct SettingsSidebarRow: View {
    let section: SettingsSection

    var body: some View {
        Label {
            Text(section.title)
        } icon: {
            Image(systemName: section.systemImage)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(SettingsIconPalette.foreground)
                .frame(width: 20, height: 20)
                .background(section.tint.gradient, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
        }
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
