import AppKit
import Core
import Foundation
import Testing
import UI

@Suite struct HostingAccountsPresenterTests {
    private let remote = Remote(name: "origin", fetchURL: "git@github.com:octo/repo.git", pushURL: "git@github.com:octo/repo.git")
    private let github = HostingTarget(kind: .github, host: "github.com", projectPath: "octo/repo")
    private let selfHosted = HostingTarget(kind: .gitlab, host: "git.corp.local", port: 8443, projectPath: "team/app")

    @Test func connectedRowShowsAccountAndSource() {
        let row = HostingAccountsPresenter.row(
            for: RemoteHostingStatus(
                remote: remote,
                state: .connected(github, HostingAccount(username: "octocat", displayName: "The Octocat"), source: .githubCLI)))
        #expect(row.remoteName == "origin")
        #expect(row.hosting == "GitHub · github.com")
        #expect(row.status == "@octocat (The Octocat) · via gh")
        #expect(row.tone == .connected)
        #expect(row.action == .none)
    }

    @Test func selfHostedGitLabRowShowsPortAndKeychainSource() {
        let row = HostingAccountsPresenter.row(
            for: RemoteHostingStatus(
                remote: remote, state: .connected(selfHosted, HostingAccount(username: "corp-dev"), source: .keychain)))
        #expect(row.hosting == "GitLab · git.corp.local:8443")
        #expect(row.status == "@corp-dev · via Keychain")
    }

    @Test func problemRowsOfferActions() {
        let noToken = HostingAccountsPresenter.row(for: RemoteHostingStatus(remote: remote, state: .noCredentials(selfHosted)))
        #expect(noToken.action == .enterToken(selfHosted))
        #expect(noToken.status.contains("glab auth login"))
        let unknown = HostingAccountsPresenter.row(for: RemoteHostingStatus(remote: remote, state: .unknownHosting(host: "git.example.org")))
        #expect(unknown.action == .chooseKind(host: "git.example.org"))
        let rejected = HostingAccountsPresenter.row(
            for: RemoteHostingStatus(
                remote: remote, state: .failed(github, HostingError(kind: .unauthorized, statusCode: 401), source: .githubCLI)))
        #expect(rejected.action == .enterToken(github))
        #expect(rejected.tone == .error)
        let certificate = HostingAccountsPresenter.row(
            for: RemoteHostingStatus(
                remote: remote,
                state: .failed(
                    selfHosted, HostingError(kind: .untrustedCertificate, certificateFingerprint: "ab01"), source: .gitlabCLI)))
        #expect(certificate.action == .trustCertificate(host: "git.corp.local", fingerprint: "ab01"))
        let unknownCertificate = HostingAccountsPresenter.row(
            for: RemoteHostingStatus(
                remote: remote, state: .failed(selfHosted, HostingError(kind: .untrustedCertificate), source: .gitlabCLI)))
        #expect(unknownCertificate.action == .none)
        #expect(HostingAccountsPresenter.row(for: RemoteHostingStatus(remote: remote, state: .notHosting)).tone == .neutral)
    }
}

@Suite struct HostingAccountsFormattingTests {
    @Test func credentialsInRemoteURLAreHidden() {
        #expect(HostingAccountsPresenter.redactingCredentials("https://user:ghp_SECRET@github.com/o/r.git") == "https://github.com/o/r.git")
        #expect(HostingAccountsPresenter.redactingCredentials("https://github.com/o/r@v2") == "https://github.com/o/r@v2")
        #expect(HostingAccountsPresenter.redactingCredentials("git@github.com:o/r.git") == "git@github.com:o/r.git")
        let row = HostingAccountsPresenter.row(
            for: RemoteHostingStatus(remote: Remote(name: "o", fetchURL: "https://x:SECRET@h/o/r", pushURL: ""), state: .notHosting))
        #expect(!row.url.contains("SECRET"))
    }

    @Test func fingerprintIsShownInPairs() {
        #expect(HostingAccountsPresenter.formatFingerprint("ab01cd") == "AB:01:CD")
    }
}

@MainActor
@Suite struct HostingAccountsModelTests {
    private func makeModel(store: MemoryTokenStore, settings: MemorySettings) -> HostingAccountsModel {
        let service = HostingAccountsService(
            tokens: store, accounts: EchoAccounts(), settings: { settings.load() })
        return HostingAccountsModel(
            title: "repo",
            remotes: {
                [
                    Remote(name: "origin", fetchURL: "https://github.com/octo/repo.git", pushURL: ""),
                    Remote(name: "corp", fetchURL: "git@git.example.org:team/app.git", pushURL: ""),
                ]
            }, service: service, tokenStore: store, settings: settings)
    }

    @Test func savedTokenAndChosenKindConnectRemotes() async {
        let store = MemoryTokenStore()
        let settings = MemorySettings()
        let model = makeModel(store: store, settings: settings)
        await model.reload()
        #expect(model.rows.map(\.status) == ["Not connected: run gh auth login or set a token", "Hosting not recognized: choose GitHub or GitLab"])

        await model.saveToken("pat-1", for: HostingTarget(kind: .github, host: "github.com", projectPath: "octo/repo"))
        #expect(model.rows[0].status == "@user-of-github.com · via Keychain")

        await model.setKind(.gitlab, forHost: "git.example.org")
        #expect(settings.load().hostKinds == ["git.example.org": .gitlab])
        #expect(model.rows[1].hosting == "GitLab · git.example.org")
        #expect(model.rows[1].action == .enterToken(HostingTarget(kind: .gitlab, host: "git.example.org", projectPath: "team/app")))

        await model.pinCertificate("abcd", forHost: "Git.Example.org")
        #expect(settings.load().pinnedCertificates == ["git.example.org": "abcd"])
    }

    @Test func staleReloadDoesNotOverwriteNewerOne() async {
        let gate = Gate()
        let store = MemoryTokenStore()
        let service = HostingAccountsService(tokens: store, accounts: EchoAccounts(), settings: { HostingSettings() })
        let calls = Counter()
        let model = HostingAccountsModel(
            title: "repo",
            remotes: {
                // Первая загрузка ждёт, вторая отвечает сразу и уже видит токен.
                if calls.next() == 1 { await gate.wait() }
                return [Remote(name: "origin", fetchURL: "https://github.com/octo/repo.git", pushURL: "")]
            }, service: service, tokenStore: store, settings: MemorySettings())
        let first = Task { await model.reload() }
        while calls.value < 1 { await Task.yield() }
        try? await store.saveToken("pat", for: "github.com", kind: .github)
        await model.reload()
        #expect(model.rows.first?.status == "@user-of-github.com · via Keychain")
        #expect(!model.isLoading)
        // Старая загрузка видела бы «нет токена», но её результат не применяется.
        try? await store.deleteToken(for: "github.com", kind: .github)
        await gate.open()
        await first.value
        #expect(model.rows.first?.status == "@user-of-github.com · via Keychain")
    }

    @Test func remoteReadFailureIsShown() async {
        let store = MemoryTokenStore()
        let service = HostingAccountsService(tokens: store, accounts: EchoAccounts(), settings: { HostingSettings() })
        let model = HostingAccountsModel(
            title: "repo", remotes: { throw GitError(kind: .notARepository) }, service: service, tokenStore: store,
            settings: MemorySettings())
        await model.reload()
        #expect(model.rows.isEmpty)
        #expect(model.errorMessage?.hasPrefix("Cannot read remotes") == true)
    }
}

@MainActor
@Suite struct RemotesWindowTests {
    @Test func titleNamesTheProjectAndWindowClosesWithProjectWindow() {
        let store = MemoryTokenStore()
        let model = HostingAccountsModel(
            title: "repo", remotes: { [] },
            service: HostingAccountsService(tokens: store, accounts: EchoAccounts(), settings: { HostingSettings() }),
            tokenStore: store, settings: MemorySettings())
        let projectWindow = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 100, height: 100), styleMask: [.titled, .closable], backing: .buffered,
            defer: true)
        projectWindow.isReleasedWhenClosed = false
        var closed = 0
        let controller = HostingAccountsWindowController(model: model, projectWindow: projectWindow) { closed += 1 }
        #expect(controller.window?.title == "Remotes — repo")
        controller.present()
        #expect(controller.window?.isVisible == true)
        projectWindow.close()
        #expect(closed == 1)
        #expect(controller.window?.isVisible == false)
    }
}

// MARK: - Фейки портов (Keychain и UserDefaults в тестах не используются)

private final class MemoryTokenStore: HostingTokenStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var tokens: [String: String] = [:]

    func token(for host: String, kind: HostingKind) async -> HostingToken? {
        lock.withLock { tokens["\(host)/\(kind)"] }.map { HostingToken(value: $0, source: .keychain) }
    }

    func saveToken(_ value: String, for host: String, kind: HostingKind) async throws {
        lock.withLock { tokens["\(host)/\(kind)"] = value }
    }

    func deleteToken(for host: String, kind: HostingKind) async throws {
        _ = lock.withLock { tokens.removeValue(forKey: "\(host)/\(kind)") }
    }
}

private final class MemorySettings: HostingSettingsStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var settings = HostingSettings()

    func load() -> HostingSettings { lock.withLock { settings } }
    func save(_ settings: HostingSettings) { lock.withLock { self.settings = settings } }
}

private actor Gate {
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var isOpen = false

    func wait() async {
        if isOpen { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func open() {
        isOpen = true
        waiters.forEach { $0.resume() }
        waiters = []
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    var value: Int { lock.withLock { count } }
    func next() -> Int { lock.withLock { count += 1; return count } }
}

private struct EchoAccounts: HostingAccountReading {
    func account(on target: HostingTarget, token: HostingToken) async throws -> HostingAccount {
        HostingAccount(username: "user-of-\(target.host)")
    }
}
