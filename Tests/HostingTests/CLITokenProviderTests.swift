import Core
import Foundation
import Testing

@testable import Hosting

/// Каталог с фейковыми исполняемыми gh/glab: настоящие CLI и токены в тестах не используются.
final class FakeCLIDirectory {
    let url: URL

    init() throws {
        url = FileManager.default.temporaryDirectory.appendingPathComponent("hosting-cli-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    deinit {
        try? FileManager.default.removeItem(at: url)
    }

    /// Скрипт `name`: пишет аргументы построчно в `<name>.args`, выбранные переменные — в `<name>.env`,
    /// затем выполняет `body`.
    func install(_ name: String, body: String) throws {
        let script = """
            #!/bin/sh
            printf '%s\\n' "$@" > "\(url.path)/\(name).args"
            echo "GH_PROMPT_DISABLED=$GH_PROMPT_DISABLED NO_PROMPT=$NO_PROMPT" > "\(url.path)/\(name).env"
            \(body)
            """
        let file = url.appendingPathComponent(name)
        try script.write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
    }

    func recordedArguments(_ name: String) -> [String]? {
        (try? String(contentsOf: url.appendingPathComponent("\(name).args"), encoding: .utf8))
            .map { $0.split(separator: "\n").map(String.init) }
    }

    func recordedEnvironment(_ name: String) -> String? {
        try? String(contentsOf: url.appendingPathComponent("\(name).env"), encoding: .utf8)
    }

    func runner(timeout: Duration = .seconds(10)) -> CLIRunner {
        let path = url.path
        return CLIRunner(environment: { ["PATH": "\(path):/usr/bin:/bin", "HOME": NSTemporaryDirectory()] },
                         extraSearchPaths: [], timeout: timeout)
    }
}

@Suite struct CLITokenProviderTests {
    @Test func readsGitHubTokenFromGh() async throws {
        let cli = try FakeCLIDirectory()
        try cli.install("gh", body: "echo 'gho_fake123'")
        let provider = CLITokenProvider(kind: .github, runner: cli.runner())
        let token = await provider.token(for: "github.com", kind: .github)
        #expect(token == HostingToken(value: "gho_fake123", source: .githubCLI))
        #expect(cli.recordedArguments("gh") == ["auth", "token", "--hostname", "github.com"])
        #expect(cli.recordedEnvironment("gh")?.contains("GH_PROMPT_DISABLED=1") == true)
    }

    @Test func readsGitLabTokenFromGlabForSelfHostedHost() async throws {
        let cli = try FakeCLIDirectory()
        try cli.install("glab", body: "printf 'glpat-fake456\\n\\n'")
        let provider = CLITokenProvider(kind: .gitlab, runner: cli.runner())
        let token = await provider.token(for: "git.corp.local", kind: .gitlab)
        #expect(token == HostingToken(value: "glpat-fake456", source: .gitlabCLI))
        #expect(cli.recordedArguments("glab") == ["config", "get", "token", "--host", "git.corp.local"])
        #expect(cli.recordedEnvironment("glab")?.contains("NO_PROMPT=1") == true)
    }

    @Test func environmentTokensAreNotOfferedToSelfHostedHosts() async throws {
        let cli = try FakeCLIDirectory()
        // gh отдаёт GH_ENTERPRISE_TOKEN любому хосту, кроме github.com.
        try cli.install("gh", body: #"[ -n "$GH_ENTERPRISE_TOKEN" ] && echo "$GH_ENTERPRISE_TOKEN" || exit 1"#)
        let path = cli.url.path
        let runner = CLIRunner(
            environment: { ["PATH": "\(path):/usr/bin:/bin", "GH_ENTERPRISE_TOKEN": "env_tok"] }, extraSearchPaths: [])
        let provider = CLITokenProvider(kind: .github, runner: runner)
        #expect(await provider.token(for: "bitbucket.org", kind: .github) == nil)
        #expect(await provider.token(for: "github.com", kind: .github)?.value == "env_tok")
    }

    @Test func noTokenWhenCLIFailsOrPrintsNothing() async throws {
        let cli = try FakeCLIDirectory()
        try cli.install("gh", body: "echo 'no oauth token found for github.com' >&2; exit 1")
        try cli.install("glab", body: "exit 0")
        #expect(await CLITokenProvider(kind: .github, runner: cli.runner()).token(for: "github.com", kind: .github) == nil)
        #expect(await CLITokenProvider(kind: .gitlab, runner: cli.runner()).token(for: "gitlab.com", kind: .gitlab) == nil)
    }

    @Test func multiWordOutputIsNotAToken() async throws {
        let cli = try FakeCLIDirectory()
        try cli.install("glab", body: "echo 'Unknown flag: --host'")
        #expect(await CLITokenProvider(kind: .gitlab, runner: cli.runner()).token(for: "gitlab.com", kind: .gitlab) == nil)
    }

    @Test func missingCLIGivesNoToken() async {
        let runner = CLIRunner(environment: { ["PATH": "/nonexistent"] }, extraSearchPaths: [])
        #expect(await CLITokenProvider(kind: .github, runner: runner).token(for: "github.com", kind: .github) == nil)
    }

    @Test func otherKindAndUnsafeHostAreNotAsked() async throws {
        let cli = try FakeCLIDirectory()
        try cli.install("gh", body: "echo 'gho_fake123'")
        let provider = CLITokenProvider(kind: .github, runner: cli.runner())
        #expect(await provider.token(for: "gitlab.com", kind: .gitlab) == nil)
        #expect(await provider.token(for: "--help", kind: .github) == nil)
        #expect(await provider.token(for: "host;rm", kind: .github) == nil)
        #expect(cli.recordedArguments("gh") == nil)
    }

    @Test func hangingCLITimesOut() async throws {
        let cli = try FakeCLIDirectory()
        try cli.install("gh", body: "sleep 10; echo late")
        let clock = ContinuousClock()
        let started = clock.now
        let token = await CLITokenProvider(kind: .github, runner: cli.runner(timeout: .milliseconds(300)))
            .token(for: "github.com", kind: .github)
        #expect(token == nil)
        #expect(clock.now - started < .seconds(5))
    }
}
