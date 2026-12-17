import Core
import Observation

/// Строка окна Remotes: remote, хостинг и под кем подключено.
public struct HostingAccountRow: Equatable, Identifiable, Sendable {
    public enum Tone: Equatable, Sendable {
        case connected, warning, error, neutral
    }

    /// Что пользователь может сделать в строке.
    public enum Action: Equatable, Sendable {
        case none
        /// Ввести PAT для хостинга (нет токена или токен отклонён).
        case enterToken(HostingTarget)
        /// Указать вид неопознанного хоста.
        case chooseKind(host: String)
        /// Закрепить сертификат хоста с показанным отпечатком SHA-256.
        case trustCertificate(host: String, fingerprint: String)
    }

    public var id: String
    public var remoteName: String
    public var url: String
    /// «GitHub · github.com», «GitLab · git.corp.local:8443», «Не хостинг».
    public var hosting: String
    /// «@octocat (The Octocat) · gh», «Нет токена», …
    public var status: String
    public var tone: Tone
    public var action: Action
}

/// Перевод состояний подключения в текст окна (без AppKit/SwiftUI — тестируется отдельно).
public enum HostingAccountsPresenter {
    public static func row(for status: RemoteHostingStatus) -> HostingAccountRow {
        let remote = status.remote
        func row(_ hosting: String, _ text: String, _ tone: HostingAccountRow.Tone, _ action: HostingAccountRow.Action)
            -> HostingAccountRow
        {
            HostingAccountRow(
                id: remote.id, remoteName: remote.name, url: redactingCredentials(remote.fetchURL), hosting: hosting, status: text,
                tone: tone, action: action)
        }
        switch status.state {
        case .notHosting:
            return row(String(localized: "Not a hosting", table: "UIGit", comment: "Remote row title"), String(localized: "Local or unsupported address", table: "UIGit", comment: "Remote row status"), .neutral, .none)
        case .unknownHosting(let host):
            return row(String(localized: "Unknown · \(host)", table: "UIGit", comment: "Remote row title; argument is the host"), String(localized: "Hosting not recognized: choose GitHub or GitLab", table: "UIGit", comment: "Remote row status"), .warning, .chooseKind(host: host))
        case .noCredentials(let target):
            let cli = target.kind == .github ? "gh auth login" : "glab auth login"
            return row(hosting(target), String(localized: "Not connected: run \(cli) or set a token", table: "UIGit", comment: "Remote row status; argument is a shell command"), .warning, .enterToken(target))
        case .connected(let target, let account, let source):
            let name = account.displayName.map { " (\($0))" } ?? ""
            return row(hosting(target), String(localized: "@\(account.username)\(name) · via \(source.displayName)", table: "UIGit", comment: "Remote row status: username, display name in parentheses or empty, token source"), .connected, .none)
        case .failed(let target, let error, let source):
            let action: HostingAccountRow.Action
            let text: String
            switch error.kind {
            case .unauthorized:
                text = String(localized: "Token from \(source.displayName) rejected (HTTP \(String(error.statusCode ?? 401)))", table: "UIGit", comment: "Remote row status: token source, HTTP code")
                action = .enterToken(target)
            case .untrustedCertificate:
                text = String(localized: "Untrusted certificate of \(target.host)", table: "UIGit", comment: "Remote row status; argument is the host")
                action = error.certificateFingerprint.map { .trustCertificate(host: target.host, fingerprint: $0) } ?? .none
            case .networkUnavailable:
                text = String(localized: "Server unavailable", table: "UIGit", comment: "Remote row status")
                action = .none
            case .rateLimited:
                text = String(localized: "Rate limit exceeded, try later", table: "UIGit", comment: "Remote row status")
                action = .none
            case .notFound, .rejected:
                text = String(localized: "Request failed (HTTP \(error.statusCode.map(String.init) ?? "?")): \(error.message)", table: "UIGit", comment: "Remote row status: HTTP code, server message")
                action = .none
            case .unexpectedResponse:
                text = String(localized: "Unexpected response: \(error.message)", table: "UIGit", comment: "Remote row status; argument is the error message")
                action = .none
            }
            return row(hosting(target), text, .error, action)
        }
    }

    /// Адрес без логина и пароля (`https://user:token@host/…` → `https://host/…`).
    public static func redactingCredentials(_ url: String) -> String {
        guard let schemeEnd = url.firstRange(of: "://") else { return url }
        let rest = url[schemeEnd.upperBound...]
        let authorityEnd = rest.firstIndex(of: "/") ?? rest.endIndex
        guard let at = rest[..<authorityEnd].lastIndex(of: "@") else { return url }
        return String(url[..<schemeEnd.upperBound]) + String(rest[rest.index(after: at)...])
    }

    /// Отпечаток для показа: пары hex через двоеточие.
    public static func formatFingerprint(_ hex: String) -> String {
        var pairs: [String] = []
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2, limitedBy: hex.endIndex) ?? hex.endIndex
            pairs.append(hex[index..<next].uppercased())
            index = next
        }
        return pairs.joined(separator: ":")
    }

    static func hosting(_ target: HostingTarget) -> String {
        let port = target.port.map { ":\($0)" } ?? ""
        return "\(target.kind.displayName) · \(target.host)\(port)"
    }
}

/// Модель окна Remotes одного репозитория: хостинги remote и подключение к ним.
@MainActor
@Observable
public final class HostingAccountsModel {
    public let title: String
    public private(set) var rows: [HostingAccountRow] = []
    public private(set) var isLoading = false
    /// Ошибка чтения remote или сохранения токена.
    public private(set) var errorMessage: String?

    /// Номер последней перезагрузки: результаты устаревших не применяются.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private let remotes: @Sendable () async throws -> [Remote]
    @ObservationIgnored private let service: HostingAccountsService
    @ObservationIgnored private let tokenStore: any HostingTokenSaving
    @ObservationIgnored private let settings: any HostingSettingsStoring

    public init(
        title: String, remotes: @escaping @Sendable () async throws -> [Remote], service: HostingAccountsService,
        tokenStore: any HostingTokenSaving, settings: any HostingSettingsStoring
    ) {
        self.title = title
        self.remotes = remotes
        self.service = service
        self.tokenStore = tokenStore
        self.settings = settings
    }

    public func reload() async {
        generation += 1
        let current = generation
        isLoading = true
        let result: Result<[HostingAccountRow], Error>
        do {
            let statuses = await service.statuses(for: try await remotes())
            result = .success(statuses.map(HostingAccountsPresenter.row(for:)))
        } catch {
            result = .failure(error)
        }
        // Пока шла эта загрузка, началась новая: её результат свежее.
        guard current == generation else { return }
        isLoading = false
        switch result {
        case .success(let rows):
            self.rows = rows
            errorMessage = nil
        case .failure(let error):
            rows = []
            errorMessage = String(localized: "Cannot read remotes: \(String(describing: error))", table: "UIGit", comment: "Remotes window error; argument is the error")
        }
    }

    /// Сохранить PAT, введённый пользователем, в Keychain и перепроверить.
    public func saveToken(_ value: String, for target: HostingTarget) async {
        do {
            try await tokenStore.saveToken(value, for: target.host, kind: target.kind)
        } catch {
            errorMessage = String(localized: "Cannot save the token: \(String(describing: type(of: error)))", table: "UIGit", comment: "Remotes window error; argument is the error type")
            return
        }
        await reload()
    }

    public func setKind(_ kind: HostingKind, forHost host: String) async {
        var current = settings.load()
        current.setKind(kind, forHost: host)
        settings.save(current)
        await reload()
    }

    public func pinCertificate(_ fingerprint: String, forHost host: String) async {
        var current = settings.load()
        current.pinCertificate(fingerprint, forHost: host)
        settings.save(current)
        await reload()
    }
}
