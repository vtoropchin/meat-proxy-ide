/// Логин и токен для https-remote. Секрет (`password`) не попадает в описания и отражение:
/// его читают только адаптер git (окружение процесса git) и тесты.
public struct RemoteCredential: Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible,
    CustomReflectable
{
    public let username: String
    /// Секрет: токен хостинга. Не логировать, не класть в argv, URL и тексты ошибок.
    public let password: String

    public init(username: String, password: String) {
        self.username = username
        self.password = password
    }

    public var description: String { "RemoteCredential(\(username), <redacted>)" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: ["username": username, "password": "<redacted>"]) }
}

/// Источник учётных данных для сетевых команд git по https (push, fetch, pull, clone,
/// ls-remote) — запасной путь после credential helper пользователя.
///
/// `remoteURL` — адрес remote, как его видит git. Нет данных (не https, хостинг не опознан,
/// токена нет) — `nil`, не ошибка. Метод вызывается с любого актора.
public protocol RemoteCredentialProviding: Sendable {
    func credential(forRemoteURL remoteURL: String) async -> RemoteCredential?
}

/// Правила учётных данных git для хостингов.
public enum RemoteCredentialRules {
    /// Токен в git передаётся паролем; хостинги ждут фиксированный логин:
    /// GitHub — `x-access-token`, GitLab — `oauth2`.
    public static func username(for kind: HostingKind) -> String {
        switch kind {
        case .github: "x-access-token"
        case .gitlab: "oauth2"
        }
    }

    /// Токен отдаётся только https-remote: по http он ушёл бы открытым текстом.
    public static func acceptsRemoteURL(_ remoteURL: String) -> Bool {
        RemoteURLParser.parse(remoteURL)?.transport == .https
    }

    /// Учётные данные remote из подключения к хостингу.
    public static func credential(for connection: HostingConnection) -> RemoteCredential {
        RemoteCredential(username: username(for: connection.target.kind), password: connection.token.value)
    }
}

extension HostingAccountsService: RemoteCredentialProviding {
    /// Учётные данные https-remote из цепочки токенов хостинга (gh → glab → Keychain).
    public func credential(forRemoteURL remoteURL: String) async -> RemoteCredential? {
        guard RemoteCredentialRules.acceptsRemoteURL(remoteURL),
            let connection = await connection(for: Remote(name: "", fetchURL: remoteURL, pushURL: remoteURL))
        else { return nil }
        return RemoteCredentialRules.credential(for: connection)
    }
}
