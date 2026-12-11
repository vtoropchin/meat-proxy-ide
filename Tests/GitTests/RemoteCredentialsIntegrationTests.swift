import Core
import Foundation
import Testing
@testable import Git

/// Токен хостинга для git по https через `GIT_ASKPASS`. Сеть не используется: remote —
/// локальный bare-репозиторий, https-адрес стоит вторым адресом remote, а хук git
/// (pre-push, reference-transaction) спрашивает askpass так же, как спросил бы сам git.
@Suite struct RemoteCredentialsIntegrationTests {
    static let token = "ghp_TEST_SECRET_7f3a9c"

    // MARK: Скрипт askpass

    @Test func askPassAnswersOnlyKnownHTTPSHost() throws {
        let askPass = try GitAskPass.make([
            ("github.com", RemoteCredential(username: "x-access-token", password: Self.token)),
            ("git.corp.local:8443", RemoteCredential(username: "oauth2", password: "gl-secret")),
        ])
        defer { askPass.remove() }

        #expect(try ask(askPass, "Username for 'https://github.com': ") == .some("x-access-token"))
        #expect(try ask(askPass, "Password for 'https://x-access-token@github.com': ") == .some(Self.token))
        #expect(try ask(askPass, "Password for 'https://GitHub.com/octo/repo.git': ") == .some(Self.token))
        #expect(try ask(askPass, "Username for 'https://git.corp.local:8443': ") == .some("oauth2"))
        // Чужой хост, другой порт, http, не запрос логина/пароля — ничего.
        #expect(try ask(askPass, "Password for 'https://evil.example': ") == nil)
        #expect(try ask(askPass, "Password for 'https://git.corp.local': ") == nil)
        #expect(try ask(askPass, "Password for 'http://github.com': ") == nil)
        #expect(try ask(askPass, "Are you sure you want to continue connecting (yes/no)? ") == nil)
    }

    @Test func askPassFileHasNoSecretAndIsPrivate() throws {
        let askPass = try GitAskPass.make([
            ("github.com", RemoteCredential(username: "x-access-token", password: Self.token))
        ])
        let script = try #require(askPass.environment["GIT_ASKPASS"])
        let manager = FileManager.default
        #expect(!(try String(contentsOfFile: script, encoding: .utf8)).contains(Self.token))
        #expect(try manager.attributesOfItem(atPath: script)[.posixPermissions] as? Int == 0o700)
        #expect(try manager.attributesOfItem(atPath: askPass.directory.path)[.posixPermissions] as? Int == 0o700)
        askPass.remove()
        #expect(!manager.fileExists(atPath: askPass.directory.path))
    }

    @Test func gitAsksAskPassAfterCredentialHelper() async throws {
        let repo = try TestRepository()
        let askPass = try GitAskPass.make([
            ("github.com", RemoteCredential(username: "x-access-token", password: Self.token))
        ])
        defer { askPass.remove() }
        let executor = GitExecutor(executableURL: GitCLI.defaultExecutableURL, directory: repo.url, environment: repo.environment)
        let request = Array("protocol=https\nhost=github.com\n\n".utf8)

        // Без helper git спрашивает askpass (GIT_TERMINAL_PROMPT=0 остаётся).
        let filled = try await executor.run(["credential", "fill"], stdin: request, environmentOverrides: askPass.environment)
        #expect(filled.stdout.utf8String.contains("username=x-access-token\n"))
        #expect(filled.stdout.utf8String.contains("password=\(Self.token)\n"))

        // Helper пользователя — первый: askpass не нужен.
        let helper = "!f() { echo username=helper-user; echo password=helper-secret; }; f"
        let fromHelper = try await executor.run(
            ["-c", "credential.helper=\(helper)", "credential", "fill"], stdin: request,
            environmentOverrides: askPass.environment)
        #expect(fromHelper.stdout.utf8String.contains("password=helper-secret\n"))
        #expect(!fromHelper.stdout.utf8String.contains(Self.token))

        // Без askpass запрос падает, а не висит.
        await #expect(throws: GitError.self) { try await executor.run(["credential", "fill"], stdin: request) }
    }

    // MARK: Сетевые команды

    @Test func pushGivesHostingTokenToGit() async throws {
        let remote = try TestRepository(bare: true)
        let repo = try TestRepository()
        try repo.write("a.txt", "a\n")
        try repo.commitAll("initial")
        // Push идёт в локальный bare, https-адрес — fetch-адрес того же remote.
        try repo.git(["remote", "add", "origin", "https://example.test/octo/repo.git"])
        try repo.git(["remote", "set-url", "--push", "origin", remote.url.path])
        let answer = repo.url.appendingPathComponent("askpass-answer")
        try installHook("pre-push", in: repo, writingAnswerTo: answer)
        let provider = FakeCredentials(["https://example.test/octo/repo.git": Self.credential])
        let client = GitRepositoryClient(root: repo.root, environment: repo.environment, credentials: provider)

        try await client.push(PushOptions(remote: "origin", refspec: "main"))

        #expect(try String(contentsOf: answer, encoding: .utf8) == Self.token + "\n" + "x-access-token\n")
        #expect(await provider.requested == ["https://example.test/octo/repo.git"])
        try expectAskPassRemoved(repo)
    }

    @Test func fetchGivesHostingTokenToGit() async throws {
        let remote = try TestRepository(bare: true)
        let source = try TestRepository()
        try source.write("a.txt", "a\n")
        try source.commitAll("initial")
        try source.git(["push", "-q", remote.url.path, "main"])
        let repo = try TestRepository()
        try repo.git(["remote", "add", "origin", remote.url.path])
        try repo.git(["remote", "set-url", "--push", "origin", "https://example.test/octo/repo.git"])
        let answer = repo.url.appendingPathComponent("askpass-answer")
        try installHook("reference-transaction", in: repo, writingAnswerTo: answer, when: "[ \"$1\" = committed ] || exit 0")
        let provider = FakeCredentials(["https://example.test/octo/repo.git": Self.credential])
        let client = GitRepositoryClient(root: repo.root, environment: repo.environment, credentials: provider)

        try await client.fetch(FetchOptions(remote: "origin"))

        #expect(try String(contentsOf: answer, encoding: .utf8) == Self.token + "\n" + "x-access-token\n")
        #expect(try repo.git(["rev-parse", "origin/main"]) == (try source.head()) + "\n")
        try expectAskPassRemoved(repo)
    }

    @Test func withoutCredentialGitRunsWithoutAskPass() async throws {
        let remote = try TestRepository(bare: true)
        let repo = try TestRepository()
        try repo.write("a.txt", "a\n")
        try repo.commitAll("initial")
        try repo.git(["remote", "add", "origin", remote.url.path])
        let answer = repo.url.appendingPathComponent("askpass-answer")
        try installHook("pre-push", in: repo, writingAnswerTo: answer)
        // Локальный адрес не https: источник не спрашивается, askpass не ставится.
        let provider = FakeCredentials([:])
        let client = GitRepositoryClient(root: repo.root, environment: repo.environment, credentials: provider)

        try await client.push(PushOptions(remote: "origin", refspec: "main"))

        #expect(try String(contentsOf: answer, encoding: .utf8) == "no-askpass\n")
        #expect(await provider.requested.isEmpty)
    }

    @Test func tokenStaysOutOfArgumentsAndErrors() async throws {
        let repo = try TestRepository()
        try repo.write("a.txt", "a\n")
        try repo.commitAll("initial")
        // Порт 1 на loopback закрыт: соединение отклоняется сразу, сеть не используется.
        let url = "https://127.0.0.1:1/octo/repo.git"
        try repo.git(["remote", "add", "origin", url])
        let provider = FakeCredentials([url: Self.credential])
        let client = GitRepositoryClient(root: repo.root, environment: repo.environment, credentials: provider)

        let error = try await #require(throws: GitError.self) {
            try await client.push(PushOptions(remote: "origin", refspec: "main"))
        }
        #expect(await provider.requested == [url])
        for text in [error.description, error.message, String(reflecting: error)] + error.arguments {
            #expect(!text.contains(Self.token))
        }

        let cloneError = try await #require(throws: CloneFailure.self) {
            try await GitRepositoryCloner(cli: GitCLI(environment: repo.environment, credentials: provider))
                .clone(remoteURL: url, into: ProjectLocation(path: repo.url.deletingLastPathComponent().appendingPathComponent("clone").path))
        }
        #expect(await provider.requested == [url, url])
        #expect(!String(reflecting: cloneError).contains(Self.token))
    }

    // MARK: Помощники

    static let credential = RemoteCredential(username: "x-access-token", password: token)

    /// Хук спрашивает askpass, как спросил бы git, и пишет ответ (пароль, логин) в файл.
    private func installHook(_ name: String, in repo: TestRepository, writingAnswerTo answer: URL, when guardLine: String = "") throws {
        let hook = repo.url.appendingPathComponent(".git/hooks/\(name)")
        try FileManager.default.createDirectory(at: hook.deletingLastPathComponent(), withIntermediateDirectories: true)
        try """
            #!/bin/sh
            \(guardLine)
            if [ -z "$GIT_ASKPASS" ]; then echo no-askpass > '\(answer.path)'; exit 0; fi
            "$GIT_ASKPASS" "Password for 'https://x-access-token@example.test': " > '\(answer.path)'
            "$GIT_ASKPASS" "Username for 'https://example.test': " >> '\(answer.path)'
            echo "$GIT_ASKPASS" > '\(answer.path).script'
            exit 0
            """.write(to: hook, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hook.path)
    }

    /// Временный скрипт askpass удалён после завершения git.
    private func expectAskPassRemoved(_ repo: TestRepository) throws {
        let record = repo.url.appendingPathComponent("askpass-answer.script")
        #expect(FileManager.default.fileExists(atPath: record.path))
        let script = try String(contentsOf: record, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        #expect(!script.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: script))
    }

    /// Запуск скрипта askpass с запросом git; `nil` — скрипт ничего не ответил (код ≠ 0).
    private func ask(_ askPass: GitAskPass, _ prompt: String) throws -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: try #require(askPass.environment["GIT_ASKPASS"]))
        process.arguments = [prompt]
        process.environment = askPass.environment
        let out = Pipe()
        process.standardOutput = out
        try process.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            #expect(data.isEmpty)
            return nil
        }
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .newlines)
    }
}

private actor FakeCredentials: RemoteCredentialProviding {
    let credentials: [String: RemoteCredential]
    private(set) var requested: [String] = []

    init(_ credentials: [String: RemoteCredential]) {
        self.credentials = credentials
    }

    func credential(forRemoteURL remoteURL: String) async -> RemoteCredential? {
        requested.append(remoteURL)
        return credentials[remoteURL]
    }
}
