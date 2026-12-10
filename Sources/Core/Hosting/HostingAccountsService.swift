/// Состояние подключения remote к хостингу.
public struct RemoteHostingStatus: Equatable, Sendable, Identifiable {
    public enum State: Equatable, Sendable {
        /// Адрес не указывает на хостинг (локальный путь, `file://`, неизвестная схема).
        case notHosting
        /// Хост не опознан как GitHub или GitLab; пользователь может указать вид в настройках.
        case unknownHosting(host: String)
        /// Хостинг опознан, токена нет ни в gh/glab, ни в Keychain.
        case noCredentials(HostingTarget)
        /// Подключено под аккаунтом; токен получен из `source`.
        case connected(HostingTarget, HostingAccount, source: HostingTokenSource)
        /// Токен есть, но запрос аккаунта не удался.
        case failed(HostingTarget, HostingError, source: HostingTokenSource)
    }

    public var remote: Remote
    public var state: State

    public init(remote: Remote, state: State) {
        self.remote = remote
        self.state = state
    }

    public var id: String { remote.id }

    /// Цель на хостинге, если хостинг опознан.
    public var target: HostingTarget? {
        switch state {
        case .notHosting, .unknownHosting: nil
        case .noCredentials(let target), .connected(let target, _, _), .failed(let target, _, _): target
        }
    }
}

/// Хостинг и токен для запросов к API (для создания и списка PR/MR).
public struct HostingConnection: Equatable, Sendable {
    public var target: HostingTarget
    public var token: HostingToken

    public init(target: HostingTarget, token: HostingToken) {
        self.target = target
        self.token = token
    }
}

/// Вариант использования: определить хостинг каждого remote и аккаунт, под которым приложение
/// к нему подключено.
public struct HostingAccountsService: Sendable {
    private let tokens: any HostingTokenProviding
    private let accounts: any HostingAccountReading
    private let settings: @Sendable () -> HostingSettings

    public init(
        tokens: any HostingTokenProviding, accounts: any HostingAccountReading,
        settings: @escaping @Sendable () -> HostingSettings
    ) {
        self.tokens = tokens
        self.accounts = accounts
        self.settings = settings
    }

    /// Цель на хостинге для remote (по fetch-адресу); `nil` — не хостинг или вид не опознан.
    public func target(for remote: Remote) async -> HostingTarget? {
        guard let location = RemoteURLParser.parse(remote.fetchURL) else { return nil }
        guard let kind = await kind(for: location.host) else { return nil }
        return HostingDetector.target(for: location, kind: kind)
    }

    /// Хостинг и токен remote; `nil` — хостинг не опознан или токена нет.
    public func connection(for remote: Remote) async -> HostingConnection? {
        guard let target = await target(for: remote),
            let token = await tokens.token(for: target.host, kind: target.kind)
        else { return nil }
        return HostingConnection(target: target, token: token)
    }

    /// Состояние каждого remote, в исходном порядке. Сервер (вид, хост, порт), общий для
    /// нескольких remote, опрашивается один раз; разные серверы — параллельно.
    public func statuses(for remotes: [Remote]) async -> [RemoteHostingStatus] {
        var kinds: [String: HostingKind?] = [:]
        var resolved: [(Remote, Resolution)] = []
        for remote in remotes {
            guard let location = RemoteURLParser.parse(remote.fetchURL) else {
                resolved.append((remote, .notHosting))
                continue
            }
            let host = HostingDetector.canonicalHost(location.host)
            if kinds[host] == nil { kinds[host] = .some(await kind(for: host)) }
            if let kind = kinds[host] ?? nil {
                resolved.append((remote, .target(HostingDetector.target(for: location, kind: kind))))
            } else {
                resolved.append((remote, .unknown(host)))
            }
        }
        let servers = Set(resolved.compactMap { $0.1.target.map(Self.server) })
        let results = await withTaskGroup(of: (HostingTarget, ServerResult).self) { group in
            for server in servers {
                group.addTask { (server, await self.connect(server)) }
            }
            var results: [HostingTarget: ServerResult] = [:]
            for await (server, result) in group { results[server] = result }
            return results
        }
        return resolved.map { remote, resolution in
            switch resolution {
            case .notHosting:
                return RemoteHostingStatus(remote: remote, state: .notHosting)
            case .unknown(let host):
                return RemoteHostingStatus(remote: remote, state: .unknownHosting(host: host))
            case .target(let target):
                let state: RemoteHostingStatus.State =
                    switch results[Self.server(target)] ?? .noCredentials {
                    case .noCredentials: .noCredentials(target)
                    case .connected(let account, let source): .connected(target, account, source: source)
                    case .failed(let error, let source): .failed(target, error, source: source)
                    }
                return RemoteHostingStatus(remote: remote, state: state)
            }
        }
    }

    private enum Resolution {
        case notHosting
        case unknown(String)
        case target(HostingTarget)

        var target: HostingTarget? {
            if case .target(let target) = self { target } else { nil }
        }
    }

    private enum ServerResult: Sendable {
        case noCredentials
        case connected(HostingAccount, HostingTokenSource)
        case failed(HostingError, HostingTokenSource)
    }

    /// Ключ сервера: цель без пути проекта (аккаунт от проекта не зависит).
    private static func server(_ target: HostingTarget) -> HostingTarget {
        var server = target
        server.projectPath = ""
        return server
    }

    /// Вид хостинга: правила без сети, затем — у кого из CLI/Keychain есть токен для хоста.
    private func kind(for host: String) async -> HostingKind? {
        if let kind = HostingDetector.kind(forHost: host, settings: settings()) { return kind }
        let canonical = HostingDetector.canonicalHost(host)
        for kind in [HostingKind.gitlab, .github] where await tokens.token(for: canonical, kind: kind) != nil {
            return kind
        }
        return nil
    }

    private func connect(_ target: HostingTarget) async -> ServerResult {
        guard let token = await tokens.token(for: target.host, kind: target.kind) else { return .noCredentials }
        do {
            return .connected(try await accounts.account(on: target, token: token), token.source)
        } catch let error as HostingError {
            return .failed(error, token.source)
        } catch is CancellationError {
            return .failed(HostingError(kind: .networkUnavailable, message: "cancelled"), token.source)
        } catch {
            return .failed(HostingError(kind: .unexpectedResponse, message: "\(type(of: error))"), token.source)
        }
    }
}
