import Core
import Foundation
import Testing

@testable import Hosting

/// Транспорт-заглушка: запоминает запросы и отвечает заданным ответом. Сеть не используется.
final class StubTransport: HTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [HTTPRequest] = []
    private let respond: @Sendable (HTTPRequest) throws -> HTTPResponse

    init(_ respond: @escaping @Sendable (HTTPRequest) throws -> HTTPResponse) {
        self.respond = respond
    }

    convenience init(status: Int, json: String) {
        self.init { _ in HTTPResponse(statusCode: status, body: Data(json.utf8)) }
    }

    var requests: [HTTPRequest] { lock.withLock { recorded } }

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        lock.withLock { recorded.append(request) }
        return try respond(request)
    }
}

@Suite struct HostingAPITests {
    let token = HostingToken(value: "tok_SECRET", source: .githubCLI)

    @Test func gitHubDotComViewerViaGraphQL() async throws {
        let transport = StubTransport(status: 200, json: #"{"data":{"viewer":{"login":"octocat","name":"The Octocat"}}}"#)
        let target = HostingTarget(kind: .github, host: "github.com", projectPath: "octo/repo")
        let account = try await HostingAPIAccountReader(transport: transport).account(on: target, token: token)
        #expect(account == HostingAccount(username: "octocat", displayName: "The Octocat"))
        let request = try #require(transport.requests.first)
        #expect(request.method == "POST")
        #expect(request.url.absoluteString == "https://api.github.com/graphql")
        #expect(request.headers["Authorization"] == "Bearer tok_SECRET")
        let body = try JSONSerialization.jsonObject(with: try #require(request.body)) as? [String: Any]
        #expect((body?["query"] as? String)?.contains("viewer") == true)
        #expect(!request.description.contains("SECRET"))
    }

    @Test func gitHubEnterpriseEndpoints() {
        let target = HostingTarget(kind: .github, host: "ghe.corp", port: 8443, projectPath: "team/app")
        let api = GitHubAPI(target: target, token: token, transport: StubTransport(status: 200, json: "{}"))
        #expect(api.restBase == "https://ghe.corp:8443/api/v3")
        #expect(api.graphQLEndpoint == "https://ghe.corp:8443/api/graphql")
        #expect(api.repositoryPath == "/repos/team/app")
    }

    @Test func gitHubRESTRequestBuildsURLWithQuery() async throws {
        let transport = StubTransport(status: 200, json: "[]")
        let api = GitHubAPI(
            target: HostingTarget(kind: .github, host: "github.com", projectPath: "octo/repo"), token: token,
            transport: transport)
        _ = try await api.rest(api.repositoryPath + "/pulls", query: [URLQueryItem(name: "state", value: "open")])
        let request = try #require(transport.requests.first)
        #expect(request.url.absoluteString == "https://api.github.com/repos/octo/repo/pulls?state=open")
        #expect(request.headers["Accept"] == "application/vnd.github+json")
    }

    @Test func gitLabSelfHostedCurrentUser() async throws {
        let transport = StubTransport(status: 200, json: #"{"id":7,"username":"corp-dev","name":"Corp Dev"}"#)
        let target = HostingTarget(kind: .gitlab, host: "git.corp.local", port: 8443, projectPath: "group/sub/app")
        let account = try await HostingAPIAccountReader(transport: transport).account(on: target, token: token)
        #expect(account == HostingAccount(username: "corp-dev", displayName: "Corp Dev"))
        let request = try #require(transport.requests.first)
        #expect(request.method == "GET")
        #expect(request.url.absoluteString == "https://git.corp.local:8443/api/v4/user")
        #expect(request.headers["Authorization"] == "Bearer tok_SECRET")
        #expect(GitLabAPI(target: target, token: token, transport: transport).projectPath == "/projects/group%2Fsub%2Fapp")
    }

    @Test(arguments: [401, 403])
    func rejectedTokenIsUnauthorized(status: Int) async {
        let transport = StubTransport(status: status, json: #"{"message":"401 Unauthorized"}"#)
        let target = HostingTarget(kind: .gitlab, host: "gitlab.com", projectPath: "g/r")
        await #expect(throws: HostingError.self) {
            try await HostingAPIAccountReader(transport: transport).account(on: target, token: token)
        }
        do {
            _ = try await HostingAPIAccountReader(transport: transport).account(on: target, token: token)
        } catch let error as HostingError {
            #expect(error.kind == .unauthorized)
            #expect(error.statusCode == status)
            #expect(!error.description.contains("SECRET"))
        } catch {
            Issue.record("unexpected \(error)")
        }
    }

    @Test(arguments: [
        (429, [String: String](), HostingError.Kind.rateLimited),
        (403, ["x-ratelimit-remaining": "0"], .rateLimited),
        (403, ["ratelimit-remaining": "0"], .rateLimited),
        (404, [:], .notFound),
        (422, [:], .rejected),
        (409, [:], .rejected),
        (500, [:], .unexpectedResponse),
    ])
    func statusCodesMapToErrorKinds(status: Int, headers: [String: String], kind: HostingError.Kind) {
        let error = APIRequester.statusError(
            HTTPResponse(statusCode: status, headers: headers, body: Data(#"{"message":"m"}"#.utf8)), request: "GET /x")
        #expect(error.kind == kind)
        #expect(error.statusCode == status)
        #expect(error.message == "GET /x: m")
    }

    @Test func graphQLErrorsAndBadJSONAreUnexpectedResponse() async {
        let target = HostingTarget(kind: .github, host: "github.com", projectPath: "o/r")
        for json in [#"{"errors":[{"message":"Bad credentials"}]}"#, "not json", #"{"data":{"viewer":{}}}"#] {
            let reader = HostingAPIAccountReader(transport: StubTransport(status: 200, json: json))
            do {
                _ = try await reader.account(on: target, token: token)
                Issue.record("expected failure for \(json)")
            } catch let error as HostingError {
                #expect(error.kind == .unexpectedResponse)
            } catch {
                Issue.record("unexpected \(error)")
            }
        }
    }

    @Test func urlErrorsMapToHostingErrors() {
        let request = HTTPRequest(url: URL(string: "https://git.corp.local/api/v4/user")!, headers: ["Authorization": "Bearer x"])
        let untrusted = URLSessionTransport.hostingError(URLError(.serverCertificateUntrusted), request: request)
        #expect((untrusted as? HostingError)?.kind == .untrustedCertificate)
        let offline = URLSessionTransport.hostingError(URLError(.notConnectedToInternet), request: request)
        #expect((offline as? HostingError)?.kind == .networkUnavailable)
        #expect(URLSessionTransport.hostingError(URLError(.cancelled), request: request) is CancellationError)
    }
}
