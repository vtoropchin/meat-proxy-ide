import Core
import Foundation
import Testing

@Suite struct RemoteURLParserTests {
    @Test(arguments: [
        ("https://github.com/octo/repo.git", RemoteLocation(transport: .https, host: "github.com", projectPath: "octo/repo")),
        ("https://github.com/octo/repo", RemoteLocation(transport: .https, host: "github.com", projectPath: "octo/repo")),
        ("https://user:pw@GitHub.com/octo/repo.git/", RemoteLocation(transport: .https, host: "github.com", projectPath: "octo/repo")),
        ("git@github.com:octo/repo.git", RemoteLocation(transport: .ssh, host: "github.com", projectPath: "octo/repo")),
        ("ssh://git@gitlab.com/group/sub/repo.git", RemoteLocation(transport: .ssh, host: "gitlab.com", projectPath: "group/sub/repo")),
        ("ssh://git@gitlab.corp.local:2222/team/app.git", RemoteLocation(transport: .ssh, host: "gitlab.corp.local", port: 2222, projectPath: "team/app")),
        ("https://git.corp.local:8443/team/app.git", RemoteLocation(transport: .https, host: "git.corp.local", port: 8443, projectPath: "team/app")),
        ("http://10.0.0.5/team/app", RemoteLocation(transport: .http, host: "10.0.0.5", projectPath: "team/app")),
        ("git://example.org/a/b.git", RemoteLocation(transport: .git, host: "example.org", projectPath: "a/b")),
        ("git+ssh://git@example.org/a/b", RemoteLocation(transport: .ssh, host: "example.org", projectPath: "a/b")),
        ("https://[::1]:8443/a/b.git", RemoteLocation(transport: .https, host: "[::1]", port: 8443, projectPath: "a/b")),
    ])
    func parsesHostingAddresses(url: String, expected: RemoteLocation) {
        #expect(RemoteURLParser.parse(url) == expected)
    }

    @Test(arguments: [
        "", "/Users/me/repo.git", "./repo", "../repo", "~/repo", "file:///tmp/repo.git", "C:/repo",
        "https://github.com/onlyowner", "https://host:notaport/a/b", "ssh://host/~user/repo.git",
        "ftp://host/a/b", "https://github.com/a/../b",
    ])
    func rejectsNonHostingAddresses(url: String) {
        #expect(RemoteURLParser.parse(url) == nil)
    }
}

@Suite struct HostingDetectorTests {
    @Test func knowsCloudHostsAndSelfHostedNames() {
        let settings = HostingSettings()
        #expect(HostingDetector.kind(forHost: "github.com", settings: settings) == .github)
        #expect(HostingDetector.kind(forHost: "ssh.github.com", settings: settings) == .github)
        #expect(HostingDetector.kind(forHost: "gitlab.com", settings: settings) == .gitlab)
        #expect(HostingDetector.kind(forHost: "gitlab.company.com", settings: settings) == .gitlab)
        #expect(HostingDetector.kind(forHost: "github.enterprise.io", settings: settings) == .github)
        #expect(HostingDetector.kind(forHost: "git.corp.local", settings: settings) == nil)
        // «github» в имени хоста не перебивает «gitlab».
        #expect(HostingDetector.kind(forHost: "github-mirror.gitlab.corp", settings: settings) == .gitlab)
    }

    @Test func userSettingOverridesHostName() {
        let settings = HostingSettings(hostKinds: ["git.corp.local": .gitlab, "code.github.corp": .gitlab])
        #expect(HostingDetector.kind(forHost: "git.corp.local", settings: settings) == .gitlab)
        #expect(HostingDetector.kind(forHost: "code.github.corp", settings: settings) == .gitlab)
        #expect(HostingDetector.kind(forHost: "github.com", settings: settings) == .github)
    }

    @Test func settingsMutationsUseCanonicalHost() {
        var settings = HostingSettings()
        settings.setKind(.gitlab, forHost: "Git.Corp.Local")
        settings.pinCertificate("ABCD", forHost: "GIT.corp.local")
        #expect(settings.hostKinds == ["git.corp.local": .gitlab])
        #expect(settings.pinnedCertificates == ["git.corp.local": "abcd"])
        #expect(HostingDetector.kind(forHost: "GIT.CORP.LOCAL", settings: settings) == .gitlab)
    }

    @Test func settingsDecodeWithMissingFields() throws {
        let decoder = JSONDecoder()
        let old = try decoder.decode(HostingSettings.self, from: Data(#"{"hostKinds":{"git.corp":"gitlab"}}"#.utf8))
        #expect(old == HostingSettings(hostKinds: ["git.corp": .gitlab]))
        let settings = HostingSettings(hostKinds: ["a": .github], pinnedCertificates: ["a": "ff"])
        #expect(try decoder.decode(HostingSettings.self, from: JSONEncoder().encode(settings)) == settings)
    }

    @Test func targetKeepsWebPortOnlyFromHTTPAddresses() throws {
        let https = try #require(RemoteURLParser.parse("https://git.corp.local:8443/team/app.git"))
        #expect(HostingDetector.target(for: https, kind: .gitlab).webBase == "https://git.corp.local:8443")
        let ssh = try #require(RemoteURLParser.parse("ssh://git@git.corp.local:2222/team/app.git"))
        #expect(HostingDetector.target(for: ssh, kind: .gitlab).webBase == "https://git.corp.local")
        // http-адрес remote: API всё равно по https, порт http не переносится.
        let http = try #require(RemoteURLParser.parse("http://gitlab.corp:8080/team/app.git"))
        #expect(HostingDetector.target(for: http, kind: .gitlab).webBase == "https://gitlab.corp")
        let cloud = try #require(RemoteURLParser.parse("git@ssh.github.com:octo/repo.git"))
        let target = HostingDetector.target(for: cloud, kind: .github)
        #expect(target.host == "github.com")
        #expect(target.isGitHubDotCom)
    }
}

@Suite struct HostingTokenTests {
    @Test func tokenValueNeverAppearsInDescriptions() {
        let token = HostingToken(value: "ghp_SECRET123", source: .githubCLI)
        #expect(!"\(token)".contains("SECRET"))
        #expect(!String(reflecting: token).contains("SECRET"))
        var dumped = ""
        dump(token, to: &dumped)
        #expect(!dumped.contains("SECRET"))
        let connection = HostingConnection(
            target: HostingTarget(kind: .github, host: "github.com", projectPath: "a/b"), token: token)
        #expect(!"\(connection)".contains("SECRET"))
    }

    @Test func chainReturnsFirstAvailableToken() async {
        let chain = HostingTokenChain([
            FakeTokens([:]),
            FakeTokens(["github.com/github": HostingToken(value: "a", source: .githubCLI)]),
            FakeTokens(["github.com/github": HostingToken(value: "b", source: .keychain)]),
        ])
        #expect(await chain.token(for: "github.com", kind: .github)?.value == "a")
        #expect(await chain.token(for: "gitlab.com", kind: .gitlab) == nil)
    }
}

@Suite struct HostingAccountsServiceTests {
    private func remote(_ name: String, _ url: String) -> Remote {
        Remote(name: name, fetchURL: url, pushURL: url)
    }

    @Test func showsAccountForEachHostingType() async {
        let tokens = FakeTokens([
            "github.com/github": HostingToken(value: "gh", source: .githubCLI),
            "gitlab.com/gitlab": HostingToken(value: "gl", source: .gitlabCLI),
            "git.corp.local/gitlab": HostingToken(value: "self", source: .gitlabCLI),
        ])
        let accounts = FakeAccounts([
            "github.com": .success(HostingAccount(username: "octocat", displayName: "The Octocat")),
            "gitlab.com": .success(HostingAccount(username: "tanuki")),
            "git.corp.local": .success(HostingAccount(username: "corp-dev")),
        ])
        let service = HostingAccountsService(tokens: tokens, accounts: accounts, settings: { HostingSettings() })
        let statuses = await service.statuses(for: [
            remote("origin", "git@github.com:octo/repo.git"),
            remote("lab", "https://gitlab.com/group/repo.git"),
            remote("corp", "https://git.corp.local:8443/team/app.git"),
            remote("local", "/tmp/repo.git"),
        ])
        #expect(statuses.map(\.remote.name) == ["origin", "lab", "corp", "local"])
        #expect(
            statuses[0].state
                == .connected(
                    HostingTarget(kind: .github, host: "github.com", projectPath: "octo/repo"),
                    HostingAccount(username: "octocat", displayName: "The Octocat"), source: .githubCLI))
        #expect(
            statuses[1].state
                == .connected(
                    HostingTarget(kind: .gitlab, host: "gitlab.com", projectPath: "group/repo"),
                    HostingAccount(username: "tanuki"), source: .gitlabCLI))
        // Self-hosted без «gitlab» в имени опознан по токену glab для этого хоста.
        #expect(
            statuses[2].state
                == .connected(
                    HostingTarget(kind: .gitlab, host: "git.corp.local", port: 8443, projectPath: "team/app"),
                    HostingAccount(username: "corp-dev"), source: .gitlabCLI))
        #expect(statuses[3].state == .notHosting)
    }

    @Test func sharedHostIsQueriedOnce() async {
        let tokens = FakeTokens(["github.com/github": HostingToken(value: "gh", source: .githubCLI)])
        let accounts = FakeAccounts(["github.com": .success(HostingAccount(username: "octocat"))])
        let service = HostingAccountsService(tokens: tokens, accounts: accounts, settings: { HostingSettings() })
        let statuses = await service.statuses(for: [
            remote("origin", "git@github.com:octo/repo.git"),
            remote("fork", "https://github.com/me/repo-fork"),
        ])
        #expect(statuses.allSatisfy { if case .connected = $0.state { true } else { false } })
        // Каждый remote сохраняет свой проект, аккаунт запрошен один раз на сервер.
        #expect(statuses.map { $0.target?.projectPath } == ["octo/repo", "me/repo-fork"])
        #expect(await accounts.calls == 1)
    }

    @Test func reportsMissingTokenUnknownHostAndFailure() async {
        let tokens = FakeTokens(["gitlab.com/gitlab": HostingToken(value: "bad", source: .keychain)])
        let unauthorized = HostingError(kind: .unauthorized, statusCode: 401, message: "401 Unauthorized")
        let accounts = FakeAccounts(["gitlab.com": .failure(unauthorized)])
        let service = HostingAccountsService(tokens: tokens, accounts: accounts, settings: { HostingSettings() })
        let statuses = await service.statuses(for: [
            remote("origin", "git@github.com:octo/repo.git"),
            remote("mirror", "git@git.example.org:team/app.git"),
            remote("lab", "git@gitlab.com:group/repo.git"),
        ])
        #expect(statuses[0].state == .noCredentials(HostingTarget(kind: .github, host: "github.com", projectPath: "octo/repo")))
        #expect(statuses[1].state == .unknownHosting(host: "git.example.org"))
        #expect(
            statuses[2].state
                == .failed(HostingTarget(kind: .gitlab, host: "gitlab.com", projectPath: "group/repo"), unauthorized, source: .keychain))
    }

    @Test func settingsDecideKindOfUnknownHost() async {
        let service = HostingAccountsService(
            tokens: FakeTokens([:]), accounts: FakeAccounts([:]),
            settings: { HostingSettings(hostKinds: ["git.example.org": .github]) })
        let origin = remote("origin", "git@git.example.org:team/app.git")
        #expect(await service.target(for: origin) == HostingTarget(kind: .github, host: "git.example.org", projectPath: "team/app"))
        #expect(await service.connection(for: origin) == nil)
    }

    @Test func connectionCarriesTargetAndToken() async {
        let token = HostingToken(value: "gh", source: .githubCLI)
        let service = HostingAccountsService(
            tokens: FakeTokens(["github.com/github": token]), accounts: FakeAccounts([:]), settings: { HostingSettings() })
        let connection = await service.connection(for: remote("origin", "https://github.com/octo/repo.git"))
        #expect(connection == HostingConnection(target: HostingTarget(kind: .github, host: "github.com", projectPath: "octo/repo"), token: token))
    }
}

/// Токен хостинга для git по https (`RemoteCredentialProviding`, GIT_ASKPASS).
@Suite struct RemoteCredentialTests {
    private let service = HostingAccountsService(
        tokens: FakeTokens([
            "github.com/github": HostingToken(value: "gh-secret", source: .githubCLI),
            "gitlab.com/gitlab": HostingToken(value: "gl-secret", source: .gitlabCLI),
        ]),
        accounts: FakeAccounts([:]), settings: { HostingSettings() })

    @Test func httpsRemoteGetsHostingUsernameAndToken() async {
        #expect(
            await service.credential(forRemoteURL: "https://github.com/octo/repo.git")
                == RemoteCredential(username: "x-access-token", password: "gh-secret"))
        #expect(
            await service.credential(forRemoteURL: "https://gitlab.com/group/sub/repo.git")
                == RemoteCredential(username: "oauth2", password: "gl-secret"))
    }

    @Test func onlyHTTPSWithKnownTokenGetsCredential() async {
        // ssh — вне задачи; по http токен ушёл бы открытым текстом; нет токена — nil.
        #expect(await service.credential(forRemoteURL: "git@github.com:octo/repo.git") == nil)
        #expect(await service.credential(forRemoteURL: "http://github.com/octo/repo.git") == nil)
        #expect(await service.credential(forRemoteURL: "https://git.unknown.org/team/app.git") == nil)
        #expect(await service.credential(forRemoteURL: "/tmp/repo.git") == nil)
    }

    @Test func credentialDoesNotPrintSecret() {
        let credential = RemoteCredential(username: "x-access-token", password: "gh-secret")
        for text in [credential.description, String(reflecting: credential), "\(credential)", String(describing: Mirror(reflecting: credential).children.map(\.value))] {
            #expect(!text.contains("gh-secret"))
        }
    }
}

// MARK: - Фейки портов

private struct FakeTokens: HostingTokenProviding {
    let tokens: [String: HostingToken]

    init(_ tokens: [String: HostingToken]) {
        self.tokens = tokens
    }

    func token(for host: String, kind: HostingKind) async -> HostingToken? {
        tokens["\(host)/\(kind.rawValue)"]
    }
}

private actor FakeAccounts: HostingAccountReading {
    let results: [String: Result<HostingAccount, HostingError>]
    private(set) var calls = 0

    init(_ results: [String: Result<HostingAccount, HostingError>]) {
        self.results = results
    }

    func account(on target: HostingTarget, token: HostingToken) async throws -> HostingAccount {
        calls += 1
        guard let result = results[target.host] else {
            throw HostingError(kind: .networkUnavailable)
        }
        return try result.get()
    }
}
