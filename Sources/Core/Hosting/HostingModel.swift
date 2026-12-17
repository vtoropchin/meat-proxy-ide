import Foundation

/// Вид хостинга git-репозиториев.
public enum HostingKind: String, Equatable, Hashable, Sendable, CaseIterable, Codable {
    /// github.com или GitHub Enterprise Server.
    case github
    /// gitlab.com или self-hosted GitLab.
    case gitlab

    public var displayName: String {
        switch self {
        case .github: "GitHub"
        case .gitlab: "GitLab"
        }
    }
}

/// Адрес remote, разобранный на хост и путь проекта.
public struct RemoteLocation: Equatable, Hashable, Sendable {
    public enum Transport: String, Equatable, Hashable, Sendable {
        case https, http, ssh, git
    }

    public var transport: Transport
    /// Имя хоста в нижнем регистре, без логина и порта.
    public var host: String
    /// Порт из адреса; для `ssh` — порт SSH, к API он не относится.
    public var port: Int?
    /// Путь проекта без ведущего `/` и суффикса `.git`: `owner/repo`, `group/subgroup/repo`.
    public var projectPath: String

    public init(transport: Transport, host: String, port: Int? = nil, projectPath: String) {
        self.transport = transport
        self.host = host
        self.port = port
        self.projectPath = projectPath
    }
}

/// Репозиторий на конкретном хостинге: куда обращаться к API.
public struct HostingTarget: Equatable, Hashable, Sendable {
    public var kind: HostingKind
    /// Хост сервера (для токенов и Keychain — ключ без порта).
    public var host: String
    /// Схема и порт веб-интерфейса/API: `https`; порт — из https-адреса remote.
    public var scheme: String
    public var port: Int?
    public var projectPath: String

    public init(kind: HostingKind, host: String, scheme: String = "https", port: Int? = nil, projectPath: String) {
        self.kind = kind
        self.host = host
        self.scheme = scheme
        self.port = port
        self.projectPath = projectPath
    }

    /// `https://host[:port]` — база веб-интерфейса.
    public var webBase: String {
        port.map { "\(scheme)://\(host):\($0)" } ?? "\(scheme)://\(host)"
    }

    /// Хост `github.com` (облачный GitHub), а не GitHub Enterprise.
    public var isGitHubDotCom: Bool { kind == .github && host == "github.com" }
}

/// Откуда получен токен.
public enum HostingTokenSource: String, Equatable, Hashable, Sendable {
    /// `gh auth token`.
    case githubCLI
    /// `glab config get token`.
    case gitlabCLI
    /// Personal access token, сохранённый пользователем в Keychain.
    case keychain

    public var displayName: String {
        switch self {
        case .githubCLI: "gh"
        case .gitlabCLI: "glab"
        case .keychain: String(localized: "Keychain", table: "Core", comment: "Token source: macOS Keychain")
        }
    }
}

/// Токен доступа к API хостинга. Значение не попадает в описания, логи и отладочный вывод.
public struct HostingToken: Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible,
    CustomReflectable
{
    /// Секрет. Использовать только для заголовка авторизации.
    public let value: String
    public let source: HostingTokenSource

    public init(value: String, source: HostingTokenSource) {
        self.value = value
        self.source = source
    }

    public var description: String { "HostingToken(\(source.rawValue), <redacted>)" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: ["source": source]) }
}

/// Аккаунт, под которым приложение подключено к хостингу.
public struct HostingAccount: Equatable, Sendable {
    /// Логин (`octocat`).
    public var username: String
    /// Отображаемое имя, если задано.
    public var displayName: String?

    public init(username: String, displayName: String? = nil) {
        self.username = username
        self.displayName = displayName
    }
}

/// Ошибка обращения к API хостинга. Сообщение не содержит токена.
public struct HostingError: Error, Equatable, Sendable, CustomStringConvertible {
    public enum Kind: Equatable, Sendable {
        /// Токен отклонён (401) или прав не хватает (403).
        case unauthorized
        /// Лимит запросов исчерпан (429, 403 с исчерпанным лимитом).
        case rateLimited
        /// Ресурс не найден или скрыт от токена (404): приватный репозиторий, неверный проект.
        case notFound
        /// Запрос отклонён проверкой сервера (409, 422): например, PR/MR уже существует.
        case rejected
        /// Сервер недоступен: сеть, DNS, тайм-аут.
        case networkUnavailable
        /// Сертификат сервера не доверен системой и не закреплён пользователем.
        case untrustedCertificate
        /// Ответ не разобран или неожиданный HTTP-статус.
        case unexpectedResponse
    }

    public var kind: Kind
    public var statusCode: Int?
    public var message: String
    /// SHA-256 сертификата сервера (hex) при `.untrustedCertificate`: его пользователь может
    /// сверить и закрепить.
    public var certificateFingerprint: String?

    public init(kind: Kind, statusCode: Int? = nil, message: String = "", certificateFingerprint: String? = nil) {
        self.kind = kind
        self.statusCode = statusCode
        self.message = message
        self.certificateFingerprint = certificateFingerprint
    }

    public var description: String {
        let status = statusCode.map { " HTTP \($0)" } ?? ""
        return "hosting request failed (\(kind)\(status)): \(message)"
    }
}

/// Настройки хостингов, заданные пользователем.
public struct HostingSettings: Equatable, Sendable, Codable {
    /// Вид хостинга для хостов, которые не определяются автоматически (self-hosted).
    public var hostKinds: [String: HostingKind]
    /// Закреплённые пользователем сертификаты self-hosted серверов: хост → SHA-256 (hex)
    /// сертификата сервера. Принимается только сертификат с этим отпечатком.
    public var pinnedCertificates: [String: String]

    public init(hostKinds: [String: HostingKind] = [:], pinnedCertificates: [String: String] = [:]) {
        self.hostKinds = hostKinds
        self.pinnedCertificates = pinnedCertificates
    }

    private enum CodingKeys: String, CodingKey {
        case hostKinds, pinnedCertificates
    }

    /// Отсутствующие поля (настройки старой версии) — значения по умолчанию, а не сброс всего.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        hostKinds = try container.decodeIfPresent([String: HostingKind].self, forKey: .hostKinds) ?? [:]
        pinnedCertificates = try container.decodeIfPresent([String: String].self, forKey: .pinnedCertificates) ?? [:]
    }

    /// Указать вид хостинга для хоста (ключ — каноническое имя хоста).
    public mutating func setKind(_ kind: HostingKind, forHost host: String) {
        hostKinds[HostingDetector.canonicalHost(host)] = kind
    }

    /// Закрепить сертификат хоста по отпечатку SHA-256 (заменяет прежний).
    public mutating func pinCertificate(_ fingerprint: String, forHost host: String) {
        pinnedCertificates[HostingDetector.canonicalHost(host)] = fingerprint.lowercased()
    }
}
