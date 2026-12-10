/// Как запустить оболочку вкладки терминала: login shell пользователя в корне проекта.
///
/// Правило без процессов и файловой системы: окружение приложения и оболочку учётной записи
/// передаёт вызывающий (Main), запускает процесс адаптер терминала в UI.
public struct TerminalLaunch: Equatable, Sendable {
    /// Абсолютный путь к оболочке.
    public let executable: String
    /// `argv[0]`: имя оболочки с ведущим «-» — так оболочка понимает, что она login
    /// (как в Terminal.app), и читает профиль пользователя: PATH, nvm, Homebrew.
    public let argv0: String
    public let arguments: [String]
    public let environment: [String: String]
    public let currentDirectory: String

    public init(
        executable: String, argv0: String, arguments: [String], environment: [String: String], currentDirectory: String
    ) {
        self.executable = executable
        self.argv0 = argv0
        self.arguments = arguments
        self.environment = environment
        self.currentDirectory = currentDirectory
    }

    /// Переменные, которые описывают чужой терминал или чужую сессию оболочки, а не пользователя:
    /// приложение, запущенное из терминала, получает их по наследству.
    static let hostSessionVariables: Set<String> = [
        "TERM_SESSION_ID", "TERM_PROGRAM_VERSION", "ITERM_SESSION_ID", "ITERM_PROFILE", "LC_TERMINAL",
        "LC_TERMINAL_VERSION", "TERMINAL_EMULATOR", "OLDPWD", "SHLVL", "_",
    ]

    /// - Parameters:
    ///   - environment: окружение приложения (из Dock оно урезано, профиль дочитает login shell).
    ///   - accountShell: оболочка учётной записи (passwd); `nil` или не абсолютный путь — `SHELL`, затем `/bin/zsh`.
    ///   - fallbackLocale: `LANG`, если в окружении нет локали (из системных настроек языка и региона).
    public static func loginShell(
        in project: ProjectLocation, environment: [String: String], accountShell: String?,
        fallbackLocale: String = "en_US.UTF-8"
    ) -> TerminalLaunch {
        let shell = [accountShell, environment["SHELL"]]
            .compactMap { $0 }
            .first { $0.hasPrefix("/") && $0.count > 1 } ?? "/bin/zsh"
        let name = shell.split(separator: "/").last.map(String.init) ?? "zsh"

        var variables = environment.filter { !hostSessionVariables.contains($0.key) }
        variables["SHELL"] = shell
        variables["TERM"] = "xterm-256color"
        variables["COLORTERM"] = "truecolor"
        variables["TERM_PROGRAM"] = "MeatProxyIDE"
        variables["PWD"] = project.path
        // Без локали (запуск из Dock) оболочка и утилиты считают вывод ASCII: кириллица и
        // символы Unicode ломаются. Заданную пользователем локаль не трогаем.
        if ["LANG", "LC_ALL", "LC_CTYPE"].allSatisfy({ (variables[$0] ?? "").isEmpty }) {
            variables["LANG"] = fallbackLocale
        }
        return TerminalLaunch(
            executable: shell, argv0: "-" + name, arguments: [], environment: variables,
            currentDirectory: project.path)
    }

    /// Окружение в виде `KEY=VALUE`, по алфавиту (для `execve`).
    public var environmentList: [String] {
        environment.map { "\($0.key)=\($0.value)" }.sorted()
    }
}
