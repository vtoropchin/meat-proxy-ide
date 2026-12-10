import Foundation

/// Источник окружения для процессов git.
///
/// Приложение, запущенное из Finder/Dock, получает урезанное окружение launchd: без PATH
/// из профиля оболочки хуки (husky, lint-staged), git-lfs и credential helper из Homebrew
/// не находятся. `loginShell` один раз читает окружение login-оболочки пользователя.
public struct GitEnvironment: Sendable {
    private let base: @Sendable () async -> [String: String]
    /// Переменные поверх базового окружения (тесты: изоляция конфигурации).
    public var overrides: [String: String]

    public init(overrides: [String: String] = [:], base: @escaping @Sendable () async -> [String: String]) {
        self.base = base
        self.overrides = overrides
    }

    /// Окружение текущего процесса.
    public static func inherited(overrides: [String: String] = [:]) -> GitEnvironment {
        GitEnvironment(overrides: overrides) { ProcessInfo.processInfo.environment }
    }

    /// Окружение login-оболочки пользователя (читается один раз, лениво; при сбое или
    /// тайм-ауте — окружение процесса).
    public static func loginShell(overrides: [String: String] = [:]) -> GitEnvironment {
        let cache = LoginShellEnvironmentCache()
        return GitEnvironment(overrides: overrides) { await cache.environment() }
    }

    /// Базовое окружение с `overrides`, без переменных git — для других CLI (gh, glab).
    public func baseEnvironment() async -> [String: String] {
        var environment = await base()
        environment.merge(overrides) { _, new in new }
        return environment
    }

    /// Итоговое окружение команды git: базовое, затем переменные, делающие git
    /// неинтерактивным и предсказуемым для разбора, затем `overrides`.
    func resolved() async -> [String: String] {
        var environment = await base()
        // Нет терминала: запрос логина/пароля должен падать, а не висеть.
        environment["GIT_TERMINAL_PROMPT"] = "0"
        // Редактор и пейджер не нужны: сообщения передаются явно, вывод читается целиком.
        environment["GIT_EDITOR"] = "true"
        environment["GIT_PAGER"] = "cat"
        // Сообщения git — по-английски: по ним классифицируются ошибки.
        environment["LC_MESSAGES"] = "C"
        environment["LANGUAGE"] = nil
        // LC_ALL перекрыл бы LC_MESSAGES: переносим его значение на кодировку и снимаем.
        if let all = environment.removeValue(forKey: "LC_ALL"), environment["LC_CTYPE"] == nil {
            environment["LC_CTYPE"] = all
        }
        environment.merge(overrides) { _, new in new }
        return environment
    }
}

private actor LoginShellEnvironmentCache {
    private var cached: [String: String]?
    private var loading: Task<[String: String], Never>?

    func environment() async -> [String: String] {
        if let cached { return cached }
        if let loading { return await loading.value }
        let task = Task { await Self.read() }
        loading = task
        let value = await task.value
        cached = value
        loading = nil
        return value
    }

    private static func read() async -> [String: String] {
        let fallback = ProcessInfo.processInfo.environment
        let shell = fallback["SHELL"].flatMap { $0.isEmpty ? nil : $0 } ?? "/bin/zsh"
        // -l -i: профиль и rc-файлы (PATH от nvm/Homebrew часто только в .zshrc).
        // Маркер отделяет вывод env от того, что печатают rc-файлы.
        let script = "printf '\\0\(ShellEnvironmentOutput.marker)\\0'; /usr/bin/env -0"
        let runner = ProcessRunner()
        let result = await withTaskGroup(of: [String: String]?.self) { group in
            group.addTask {
                guard
                    let output = try? await runner.run(
                        executable: URL(fileURLWithPath: shell), arguments: ["-l", "-i", "-c", script],
                        currentDirectory: URL(fileURLWithPath: NSHomeDirectory()), environment: fallback),
                    output.exitCode == 0
                else { return nil }
                return ShellEnvironmentOutput.parse(output.stdout)
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(5))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
        guard var environment = result, environment["PATH"] != nil else { return fallback }
        // Переменные сессии launchd (ssh-agent, Keychain) важнее значений из оболочки.
        for key in ["SSH_AUTH_SOCK", "TMPDIR", "__CF_USER_TEXT_ENCODING"] {
            if let value = fallback[key] { environment[key] = value }
        }
        return environment
    }
}

/// Вывод `env -0` после маркера: rc-файлы оболочки могут печатать что угодно до него.
enum ShellEnvironmentOutput {
    static let marker = "__MEATPROXYIDE_ENV__"

    static func parse(_ bytes: [UInt8]) -> [String: String]? {
        let fields = bytes.split(separator: 0, omittingEmptySubsequences: false)
        guard let markerIndex = fields.firstIndex(where: { String(decoding: $0, as: UTF8.self) == marker })
        else { return nil }
        var environment: [String: String] = [:]
        for field in fields[(markerIndex + 1)...] where !field.isEmpty {
            let entry = String(decoding: field, as: UTF8.self)
            guard let equals = entry.firstIndex(of: "=") else { continue }
            environment[String(entry[..<equals])] = String(entry[entry.index(after: equals)...])
        }
        return environment
    }
}
