// Порты Core для хостингов (GitHub, GitLab). Реализации — модуль Hosting (CLI gh/glab,
// Keychain, HTTP-клиенты), настройки — Main. Потребители: окно аккаунтов, создание и список PR/MR.
//
// Общие правила: методы вызываются с любого актора; токен (`HostingToken.value`) не
// логируется и не сохраняется нигде, кроме Keychain по явному действию пользователя.

/// Источник токена для хоста. Нет токена — `nil` (не ошибка): цепочка переходит к следующему.
public protocol HostingTokenProviding: Sendable {
    func token(for host: String, kind: HostingKind) async -> HostingToken?
}

/// Сохранение personal access token, введённого пользователем (фолбэк, когда нет gh/glab).
/// Окну ввода токена нужен только этот срез: читать секрет ему незачем.
public protocol HostingTokenSaving: Sendable {
    func saveToken(_ value: String, for host: String, kind: HostingKind) async throws
    func deleteToken(for host: String, kind: HostingKind) async throws
}

/// Хранилище PAT: и источник токена в цепочке, и сохранение.
public typealias HostingTokenStoring = HostingTokenProviding & HostingTokenSaving

/// Чтение аккаунта, которому принадлежит токен. Ошибки — `HostingError`.
public protocol HostingAccountReading: Sendable {
    func account(on target: HostingTarget, token: HostingToken) async throws -> HostingAccount
}

/// Настройки хостингов пользователя.
public protocol HostingSettingsStoring: Sendable {
    func load() -> HostingSettings
    func save(_ settings: HostingSettings)
}

/// Цепочка источников токена: первый ответивший побеждает (gh/glab, затем Keychain).
public struct HostingTokenChain: HostingTokenProviding {
    public let providers: [any HostingTokenProviding]

    public init(_ providers: [any HostingTokenProviding]) {
        self.providers = providers
    }

    public func token(for host: String, kind: HostingKind) async -> HostingToken? {
        for provider in providers {
            if Task.isCancelled { return nil }
            if let token = await provider.token(for: host, kind: kind) { return token }
        }
        return nil
    }
}
