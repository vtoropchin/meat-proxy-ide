import Core
import Foundation

/// Общая часть клиентов API: сборка URL, авторизация, разбор статуса и JSON.
struct APIRequester: Sendable {
    let token: HostingToken
    let transport: any HTTPTransport
    let userAgent = "MeatProxyIDE"

    /// `base` + путь (уже закодированный) + параметры запроса.
    func url(base: String, path: String, query: [URLQueryItem] = []) throws -> URL {
        guard var components = URLComponents(string: base) else {
            throw HostingError(kind: .unexpectedResponse, message: "bad API base \(base)")
        }
        if !path.isEmpty {
            components.percentEncodedPath += path.hasPrefix("/") ? path : "/" + path
        }
        if !query.isEmpty { components.queryItems = query }
        guard let url = components.url else {
            throw HostingError(kind: .unexpectedResponse, message: "bad API path \(path)")
        }
        return url
    }

    /// Запрос с авторизацией; статус вне 2xx — `HostingError`.
    func send(_ method: String, _ url: URL, json body: Data?, accept: String) async throws -> HTTPResponse {
        var headers = [
            "Authorization": "Bearer \(token.value)",
            "Accept": accept,
            "User-Agent": userAgent,
        ]
        if body != nil { headers["Content-Type"] = "application/json" }
        let response = try await transport.send(HTTPRequest(method: method, url: url, headers: headers, body: body))
        guard (200..<300).contains(response.statusCode) else {
            throw Self.statusError(response, request: "\(method) \(url.path())")
        }
        return response
    }

    static func statusError(_ response: HTTPResponse, request: String) -> HostingError {
        let message = (try? JSONSerialization.jsonObject(with: response.body) as? [String: Any])
            .flatMap { ($0["message"] as? String) ?? ($0["error"] as? String) } ?? ""
        let kind: HostingError.Kind
        switch response.statusCode {
        case 429: kind = .rateLimited
        // GitHub и GitLab сообщают об исчерпанном лимите и через 403 с нулевым остатком.
        case 403 where response.headers["x-ratelimit-remaining"] == "0" || response.headers["ratelimit-remaining"] == "0":
            kind = .rateLimited
        case 401, 403: kind = .unauthorized
        case 404: kind = .notFound
        case 409, 422: kind = .rejected
        default: kind = .unexpectedResponse
        }
        return HostingError(
            kind: kind, statusCode: response.statusCode,
            message: message.isEmpty ? request : "\(request): \(message.prefix(300))")
    }

    static func jsonObject(_ data: Data) throws -> [String: Any] {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw HostingError(kind: .unexpectedResponse, message: "response is not a JSON object")
        }
        return object
    }
}

/// Клиент API GitHub (github.com и GitHub Enterprise Server): REST v3 и GraphQL v4.
public struct GitHubAPI: Sendable {
    public let target: HostingTarget
    private let requester: APIRequester

    public init(target: HostingTarget, token: HostingToken, transport: any HTTPTransport) {
        self.target = target
        requester = APIRequester(token: token, transport: transport)
    }

    /// `https://api.github.com` или `https://<host>/api/v3` у GitHub Enterprise.
    public var restBase: String { target.isGitHubDotCom ? "https://api.github.com" : "\(target.webBase)/api/v3" }
    /// `https://api.github.com/graphql` или `https://<host>/api/graphql`.
    public var graphQLEndpoint: String {
        target.isGitHubDotCom ? "https://api.github.com/graphql" : "\(target.webBase)/api/graphql"
    }

    /// `owner/repo` в пути REST (`/repos/{owner}/{repo}`), сегменты закодированы.
    public var repositoryPath: String { "/repos/" + target.projectPath.split(separator: "/").map { encodeSegment(String($0)) }.joined(separator: "/") }

    /// Запрос REST. `path` — от корня API, закодированный (`/user`, `/repos/o/r/pulls`).
    public func rest(_ path: String, method: String = "GET", query: [URLQueryItem] = [], json body: Data? = nil)
        async throws -> HTTPResponse
    {
        let url = try requester.url(base: restBase, path: path, query: query)
        return try await requester.send(method, url, json: body, accept: "application/vnd.github+json")
    }

    /// Запрос GraphQL; возвращает объект `data`. Ошибки GraphQL — `HostingError`.
    public func graphQL(_ query: String, variables: [String: any Sendable] = [:]) async throws -> [String: Any] {
        let body = try JSONSerialization.data(withJSONObject: ["query": query, "variables": variables])
        let url = try requester.url(base: graphQLEndpoint, path: "")
        let response = try await requester.send("POST", url, json: body, accept: "application/json")
        let object = try APIRequester.jsonObject(response.body)
        if let errors = object["errors"] as? [[String: Any]], !errors.isEmpty {
            let message = errors.compactMap { $0["message"] as? String }.joined(separator: "; ")
            throw HostingError(kind: .unexpectedResponse, statusCode: response.statusCode, message: String(message.prefix(300)))
        }
        guard let data = object["data"] as? [String: Any] else {
            throw HostingError(kind: .unexpectedResponse, message: "GraphQL response without data")
        }
        return data
    }

    /// Аккаунт владельца токена (GraphQL `viewer`).
    public func viewer() async throws -> HostingAccount {
        let data = try await graphQL("query { viewer { login name } }")
        guard let viewer = data["viewer"] as? [String: Any], let login = viewer["login"] as? String, !login.isEmpty
        else { throw HostingError(kind: .unexpectedResponse, message: "GraphQL viewer without login") }
        return HostingAccount(username: login, displayName: (viewer["name"] as? String).flatMap { $0.isEmpty ? nil : $0 })
    }
}

/// Клиент REST API v4 GitLab (gitlab.com и self-hosted).
public struct GitLabAPI: Sendable {
    public let target: HostingTarget
    private let requester: APIRequester

    public init(target: HostingTarget, token: HostingToken, transport: any HTTPTransport) {
        self.target = target
        requester = APIRequester(token: token, transport: transport)
    }

    /// `https://<host>[:port]/api/v4`.
    public var restBase: String { "\(target.webBase)/api/v4" }

    /// `/projects/<id>` с путём проекта, закодированным целиком (`group%2Frepo`).
    public var projectPath: String { "/projects/" + encodeSegment(target.projectPath) }

    /// Запрос REST. `path` — от `/api/v4`, закодированный (`/user`, `/projects/g%2Fr/merge_requests`).
    public func rest(_ path: String, method: String = "GET", query: [URLQueryItem] = [], json body: Data? = nil)
        async throws -> HTTPResponse
    {
        let url = try requester.url(base: restBase, path: path, query: query)
        return try await requester.send(method, url, json: body, accept: "application/json")
    }

    /// Аккаунт владельца токена (`GET /user`).
    public func currentUser() async throws -> HostingAccount {
        let object = try APIRequester.jsonObject(try await rest("/user").body)
        guard let username = object["username"] as? String, !username.isEmpty else {
            throw HostingError(kind: .unexpectedResponse, message: "GitLab /user without username")
        }
        return HostingAccount(username: username, displayName: (object["name"] as? String).flatMap { $0.isEmpty ? nil : $0 })
    }
}

/// Кодирование одного сегмента пути: `/` тоже кодируется.
func encodeSegment(_ segment: String) -> String {
    var allowed = CharacterSet.urlPathAllowed
    allowed.remove("/")
    return segment.addingPercentEncoding(withAllowedCharacters: allowed) ?? segment
}

/// `HostingAccountReading` поверх клиентов API.
public struct HostingAPIAccountReader: HostingAccountReading {
    private let transport: any HTTPTransport

    public init(transport: any HTTPTransport) {
        self.transport = transport
    }

    public func account(on target: HostingTarget, token: HostingToken) async throws -> HostingAccount {
        switch target.kind {
        case .github: try await GitHubAPI(target: target, token: token, transport: transport).viewer()
        case .gitlab: try await GitLabAPI(target: target, token: token, transport: transport).currentUser()
        }
    }
}
