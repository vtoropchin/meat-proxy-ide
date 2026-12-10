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

    static func installCommands(windows: WindowManager) {
        guard let mainMenu = NSApp.mainMenu else { return }
        TerminalCommands.install(in: mainMenu, windows: windows)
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
