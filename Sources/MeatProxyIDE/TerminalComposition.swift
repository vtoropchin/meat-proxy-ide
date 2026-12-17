import AppKit
import Core
import Darwin
import Foundation
import UI

/// Сборка встроенного терминала (Main): окружение процесса, оболочка учётной записи, команда ⌥F12.
@MainActor
enum TerminalComposition {
    /// Login shell пользователя в корне проекта. Окружение приложения из Dock урезано —
    /// профиль (PATH, nvm, Homebrew) дочитывает сама login-оболочка.
    static func launch(in project: ProjectLocation) -> TerminalLaunch {
        TerminalLaunch.loginShell(
            in: project, environment: ProcessInfo.processInfo.environment, accountShell: accountShell(),
            fallbackLocale: systemLocale())
    }

    /// ⌥F12 в слоте реестра команд: заменяет стандартное переключение панели Terminal
    /// на `WindowManager.toggleTerminal` (показать, отдать фокус или скрыть).
    static var toggleCommand: Command {
        Command(
            id: .terminalToolWindow, title: String(localized: "Terminal", table: "Core", comment: "View menu item: terminal tool window"), menu: MenuPlacement(.view, group: 0, order: 500),
            isEnabled: { $0.projectWindow?.context.layout.zone(of: .terminal) != nil },
            perform: { $0.windows?.toggleTerminal(nil) })
    }

    /// Оболочка из записи пользователя (passwd), как у Terminal.app; удалённая (например,
    /// снесённый fish из Homebrew) не берётся — иначе вкладка закрывалась бы сразу.
    private static func accountShell() -> String? {
        guard let entry = getpwuid(getuid()), let shell = entry.pointee.pw_shell else { return nil }
        let path = String(cString: shell)
        return FileManager.default.isExecutableFile(atPath: path) ? path : nil
    }

    /// Локаль системных настроек в форме `ru_RU.UTF-8`, как её выставляет Terminal.app.
    private static func systemLocale() -> String {
        let locale = Locale.current
        guard let language = locale.language.languageCode?.identifier,
              let region = locale.region?.identifier
        else { return "en_US.UTF-8" }
        return "\(language)_\(region).UTF-8"
    }
}
