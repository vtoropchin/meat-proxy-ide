import Core
import Foundation

/// Токен из CLI хостинга: `gh auth token --hostname <host>` для GitHub,
/// `glab config get token --host <host>` для GitLab.
///
/// CLI не установлен, не авторизован для хоста, упал или завис — `nil`: цепочка перейдёт к
/// Keychain. Токен не логируется; stderr CLI отбрасывается.
public struct CLITokenProvider: HostingTokenProviding {
    public let kind: HostingKind
    private let runner: CLIRunner

    public init(kind: HostingKind, runner: CLIRunner) {
        self.kind = kind
        self.runner = runner
    }

    /// Имя исполняемого файла CLI.
    public var executableName: String {
        switch kind {
        case .github: "gh"
        case .gitlab: "glab"
        }
    }

    func arguments(for host: String) -> [String] {
        switch kind {
        case .github: ["auth", "token", "--hostname", host]
        case .gitlab: ["config", "get", "token", "--host", host]
        }
    }

    public func token(for host: String, kind: HostingKind) async -> HostingToken? {
        guard kind == self.kind, Self.isSafeHost(host) else { return nil }
        let environment = [
            // Никаких интерактивных запросов и проверок обновлений.
            "GH_PROMPT_DISABLED": "1", "GH_NO_UPDATE_NOTIFIER": "1", "GLAB_CHECK_UPDATE": "false",
            "NO_PROMPT": "1", "NO_COLOR": "1",
        ]
        guard
            let output = try? await runner.run(
                executableName, arguments(for: host), extraEnvironment: environment,
                removing: Self.environmentTokenVariables(for: host)),
            output.exitCode == 0
        else { return nil }
        guard let value = Self.tokenValue(output.stdout) else { return nil }
        return HostingToken(value: value, source: kind == .github ? .githubCLI : .gitlabCLI)
    }

    /// Переменные с токеном, которые CLI подставляет для любого хоста (например,
    /// `GH_ENTERPRISE_TOKEN` для всех хостов кроме github.com). Для хостов кроме облачных они
    /// снимаются: токен уходит только хосту, для которого CLI авторизован явно (`gh auth login`,
    /// `glab auth login`), а не каждому опознанному по имени или опросом.
    static func environmentTokenVariables(for host: String) -> [String] {
        if host == "github.com" || host == "gitlab.com" { return [] }
        return [
            "GH_TOKEN", "GITHUB_TOKEN", "GH_ENTERPRISE_TOKEN", "GITHUB_ENTERPRISE_TOKEN", "GH_HOST",
            "GITLAB_TOKEN", "GITLAB_ACCESS_TOKEN", "OAUTH_TOKEN", "GITLAB_HOST", "GL_HOST",
        ]
    }

    /// Токен — одна непустая строка без пробелов; иное (справка, предупреждения) не токен.
    static func tokenValue(_ data: Data) -> String? {
        let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !text.contains(where: { $0.isWhitespace || $0.isNewline }),
            text.unicodeScalars.allSatisfy({ $0.isASCII && $0.value >= 0x21 && $0.value < 0x7F })
        else { return nil }
        return text
    }

    /// Хост из адреса remote попадает в аргументы CLI: не допускаем опций и мусора.
    static func isSafeHost(_ host: String) -> Bool {
        !host.isEmpty && !host.hasPrefix("-")
            && host.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "-.[]:".contains($0)) }
    }
}
