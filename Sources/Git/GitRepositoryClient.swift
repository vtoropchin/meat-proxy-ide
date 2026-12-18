import Core
import Foundation

/// Клиент git CLI одного репозитория: реализует порты Core (`GitClient`).
public struct GitRepositoryClient: GitClient {
    public let root: RepositoryRoot
    let executor: GitExecutor

    /// `credentials` — запасной источник логина/токена для https-remote (`GIT_ASKPASS`,
    /// см. `GitAskPass`); `nil` — только окружение пользователя.
    public init(
        root: RepositoryRoot, executableURL: URL = GitCLI.defaultExecutableURL, environment: GitEnvironment,
        credentials: (any RemoteCredentialProviding)? = nil
    ) {
        self.root = root
        self.executor = GitExecutor(
            executableURL: executableURL, directory: URL(fileURLWithPath: root.path), environment: environment,
            credentials: credentials)
    }

    // MARK: RepositoryStatusReading

    public func status() async throws -> WorkingTreeStatus {
        // --no-optional-locks: фоновое чтение не берёт index.lock и не мешает git пользователя.
        let output = try await executor.run([
            "--no-optional-locks", "status", "--porcelain=v2", "--branch", "-z", "--untracked-files=all",
        ])
        return try StatusParser.parse(output.stdout)
    }

    public func inProgressOperation() async throws -> InProgressOperation {
        let markers: [(String, InProgressOperation)] = [
            ("rebase-merge", .rebase), ("rebase-apply", .rebase), ("MERGE_HEAD", .merge),
            ("CHERRY_PICK_HEAD", .cherryPick), ("REVERT_HEAD", .revert),
        ]
        let output = try await executor.run(["rev-parse"] + markers.flatMap { ["--git-path", $0.0] })
        let paths = GitText.lines(output.stdout).map(\.utf8String)
        guard paths.count == markers.count else {
            throw GitError(kind: .unexpectedOutput, arguments: ["rev-parse", "--git-path"], message: output.stdout.utf8String)
        }
        for (path, marker) in zip(paths, markers) {
            let url = path.hasPrefix("/") ? URL(fileURLWithPath: path) : executor.directory.appendingPathComponent(path)
            if FileManager.default.fileExists(atPath: url.path) { return marker.1 }
        }
        return .none
    }

    // MARK: DiffReading

    public func diff(_ target: DiffTarget, paths: [RepoPath], contextLines: Int) async throws -> [FileDiff] {
        let common = [
            "--no-color", "--no-ext-diff", "--no-textconv", "--no-relative", "--submodule=short",
            "--src-prefix=a/", "--dst-prefix=b/", "-U\(max(contextLines, 0))",
        ]
        let pathspec = ["--"] + paths.map(\.rawValue)
        let output: ProcessOutput
        switch target {
        case .workingTree:
            output = try await executor.run(["diff"] + common + pathspec)
        case .staged:
            output = try await executor.run(["diff", "--cached", "-M"] + common + pathspec)
        case .workingTreeAgainstHead:
            output = try await executor.run(["diff", "HEAD", "-M"] + common + pathspec)
        case .untracked(let path):
            // --no-index возвращает 1, если файлы различаются.
            output = try await executor.run(
                ["diff", "--no-index"] + common + ["--", "/dev/null", path.rawValue], acceptedExitCodes: [0, 1])
        case .commit(let id):
            output = try await executor.run(
                ["diff-tree", "-p", "-r", "--root", "-M", "--no-commit-id", "--diff-merges=first-parent"]
                    + common + [id.hex] + pathspec)
        case .range(let base, let head):
            // Идентификаторы приходят от хостинга: в git попадают только полные hex.
            guard ObjectID.fullHex(base.hex) != nil, ObjectID.fullHex(head.hex) != nil else {
                throw GitError(kind: .commandFailed, arguments: ["diff"], message: "diff range needs full object ids")
            }
            output = try await executor.run(["diff", "-M"] + common + ["\(base.hex)...\(head.hex)"] + pathspec)
        case .commitSpan(let oldest, let newest):
            guard ObjectID.fullHex(oldest.hex) != nil, ObjectID.fullHex(newest.hex) != nil else {
                throw GitError(kind: .commandFailed, arguments: ["diff"], message: "diff span needs full object ids")
            }
            // От первого родителя старшего коммита; у корневого — от пустого дерева.
            let parent = try await executor.run(["rev-parse", "--verify", "-q", "\(oldest.hex)^"], acceptedExitCodes: [0, 1])
            let base: String
            if parent.exitCode == 0 {
                base = parent.stdout.utf8String.trimmingCharacters(in: .whitespacesAndNewlines)
            } else {
                base = try await executor.run(["hash-object", "-t", "tree", "--stdin"], stdin: []).stdout.utf8String
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            }
            output = try await executor.run(["diff", "-M"] + common + [base, newest.hex] + pathspec)
        }
        return try DiffParser.parse(output.stdout)
    }

    public func content(of path: RepoPath, at version: FileVersion) async throws -> [UInt8] {
        let object: String
        switch version {
        case .workingTree:
            let url = executor.directory.appendingPathComponent(path.rawValue)
            do {
                return [UInt8](try Data(contentsOf: url))
            } catch {
                throw GitError(kind: .commandFailed, message: String(localized: "cannot read \(path.rawValue): \(error.localizedDescription)", table: "Core", comment: "Error; path, then the system reason"))
            }
        case .head: object = "HEAD:\(path.rawValue)"
        case .index: object = ":\(path.rawValue)"
        case .commit(let id): object = "\(id.hex):\(path.rawValue)"
        }
        // --filters: содержимое в виде рабочего дерева (eol, smudge), сравнимое с файлом на диске.
        return try await executor.run(["cat-file", "--filters", object]).stdout
    }

    // MARK: HistoryReading

    public func log(_ query: LogQuery) async throws -> [Commit] {
        var arguments = ["log", "--no-color", "--no-show-signature", LogParser.format]
        if query.topoOrder { arguments.append("--topo-order") }
        if let maxCount = query.maxCount { arguments.append("--max-count=\(maxCount)") }
        if query.skip > 0 { arguments.append("--skip=\(query.skip)") }
        switch query.revisions {
        case .head: arguments.append("HEAD")
        case .all: arguments.append("--all")
        case .revisions(let revisions): arguments += ["--end-of-options"] + revisions
        }
        arguments += ["--"] + query.paths.map(\.rawValue)
        // До первого коммита истории нет; git log HEAD в этом случае завершается ошибкой.
        if query.revisions == .head, try await !hasHead() { return [] }
        return try LogParser.parse(try await executor.run(arguments).stdout)
    }

    public func refs() async throws -> [Ref] {
        let output = try await executor.run([
            "for-each-ref", RefParser.format, "refs/heads", "refs/remotes", "refs/tags",
        ])
        return try RefParser.parse(output.stdout)
    }

    public func remotes() async throws -> [Remote] {
        RemoteParser.parse(try await executor.run(["remote", "-v"]).stdout)
    }

    // MARK: IndexWriting

    public func stage(_ paths: [RepoPath]) async throws {
        guard !paths.isEmpty else { return }
        try await executor.run(["add", "-A", "--"] + paths.map(\.rawValue))
    }

    public func unstage(_ paths: [RepoPath]) async throws {
        guard !paths.isEmpty else { return }
        if try await hasHead() {
            try await executor.run(["restore", "--staged", "--"] + paths.map(\.rawValue))
        } else {
            // До первого коммита сравнивать не с чем: убрать из индекса целиком.
            try await executor.run(["rm", "--cached", "-r", "-q", "--"] + paths.map(\.rawValue))
        }
    }

    public func applyToIndex(_ patch: IndexPatch) async throws {
        try await executor.run(Self.applyArguments(for: patch), stdin: patch.bytes)
    }

    public func discardWorkingTreeChanges(_ paths: [RepoPath]) async throws {
        guard !paths.isEmpty else { return }
        try await executor.run(["restore", "--worktree", "--"] + paths.map(\.rawValue))
    }

    // MARK: CommitWriting

    public func commit(message: String, options: CommitOptions) async throws -> ObjectID {
        try await executor.run(Self.commitArguments(options), stdin: Array(message.utf8))
        let head = try await executor.run(["rev-parse", "--verify", "HEAD"]).stdout.utf8String
        return ObjectID(head.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    // MARK: RemoteSyncing

    public func fetch(_ options: FetchOptions) async throws {
        var arguments = ["fetch"]
        if options.prune { arguments.append("--prune") }
        if let remote = options.remote {
            arguments += ["--", remote] + options.refspecs
        } else if !options.refspecs.isEmpty {
            throw GitError(kind: .commandFailed, arguments: arguments, message: "fetch: refspecs require remote")
        } else {
            arguments.append("--all")
        }
        try await executor.runNetwork(arguments, remoteURLs: await credentialURLs(remote: options.remote))
    }

    public func pull(_ options: PullOptions) async throws {
        var arguments = ["pull", "--no-edit"]
        switch options.mode {
        case .configured: break
        case .merge: arguments.append("--no-rebase")
        case .rebase: arguments.append("--rebase")
        case .fastForwardOnly: arguments.append("--ff-only")
        }
        if let remote = options.remote {
            arguments += ["--", remote]
            if let branch = options.branch { arguments.append(branch) }
        } else if options.branch != nil {
            throw GitError(kind: .commandFailed, arguments: arguments, message: "pull: branch requires remote")
        }
        try await executor.runNetwork(arguments, remoteURLs: await credentialURLs(remote: options.remote))
    }

    public func push(_ options: PushOptions) async throws {
        var arguments = ["push"]
        if options.setUpstream { arguments.append("--set-upstream") }
        if options.forceWithLease { arguments.append("--force-with-lease") }
        if options.tags { arguments.append("--tags") }
        if options.followTags { arguments.append("--follow-tags") }
        if let remote = options.remote {
            arguments += ["--", remote]
            if let refspec = options.refspec { arguments.append(refspec) }
        } else if options.refspec != nil {
            throw GitError(kind: .commandFailed, arguments: arguments, message: "push: refspec requires remote")
        }
        try await executor.runNetwork(arguments, remoteURLs: await credentialURLs(remote: options.remote))
    }

    // MARK: BranchOperating

    public func checkout(_ target: CheckoutTarget) async throws {
        switch target {
        case .branch(let name):
            try await executor.run(["switch", "--end-of-options", name])
        case .newBranch(let name, let startPoint):
            try await executor.run(["switch", "-c", name, "--end-of-options"] + (startPoint.map { [$0] } ?? []))
        case .detached(let revision):
            try await executor.run(["switch", "--detach", "--end-of-options", revision])
        }
    }

    public func createBranch(_ name: String, startPoint: String?) async throws {
        try await executor.run(["branch", "--end-of-options", name] + (startPoint.map { [$0] } ?? []))
    }

    public func deleteBranch(_ name: String, force: Bool) async throws {
        try await executor.run(["branch", force ? "-D" : "-d", "--end-of-options", name])
    }

    public func renameBranch(_ name: String, to newName: String) async throws {
        try await executor.run(["branch", "-m", "--end-of-options", name, newName])
    }

    public func merge(_ revision: String, options: MergeOptions) async throws {
        var arguments = ["merge", "--no-edit"]
        switch options.fastForward {
        case .configured: break
        case .noFastForward: arguments.append("--no-ff")
        case .fastForwardOnly: arguments.append("--ff-only")
        }
        arguments += ["--end-of-options", revision]
        try await executor.run(arguments)
    }

    public func rebase(onto revision: String) async throws {
        try await executor.run(["rebase", "--end-of-options", revision])
    }

    public func control(_ operation: InProgressOperation, _ action: OperationControl) async throws {
        let command: String
        switch operation {
        case .merge: command = "merge"
        case .rebase: command = "rebase"
        case .cherryPick: command = "cherry-pick"
        case .revert: command = "revert"
        case .none:
            throw GitError(kind: .commandFailed, message: String(localized: "no operation in progress", table: "Core", comment: "Error: nothing to continue or abort"))
        }
        let flag: String
        switch action {
        case .continue: flag = "--continue"
        case .abort: flag = "--abort"
        case .skip:
            guard operation != .merge else {
                throw GitError(kind: .commandFailed, arguments: [command], message: "merge cannot skip")
            }
            flag = "--skip"
        }
        try await executor.run([command, flag])
    }

    // MARK: CommitApplying

    public func cherryPick(_ commit: ObjectID, mainline: Int?) async throws {
        try await executor.run(["cherry-pick"] + (mainline.map { ["-m", String($0)] } ?? []) + ["--end-of-options", commit.hex])
    }

    public func revert(_ commit: ObjectID, mainline: Int?) async throws {
        try await executor.run(["revert", "--no-edit"] + (mainline.map { ["-m", String($0)] } ?? []) + ["--end-of-options", commit.hex])
    }

    // MARK: Внутреннее

    /// Адреса, для которых сетевой команде нужны учётные данные: fetch- и push-адрес
    /// названного remote (имя не найдено — это сам адрес), без имени — все remote
    /// (pull/fetch --all). Без источника учётных данных — пусто, `remote -v` не читается.
    func credentialURLs(remote: String?) async -> [String] {
        guard executor.credentials != nil else { return [] }
        let remotes = (try? await remotes()) ?? []
        guard let remote else { return remotes.flatMap { [$0.fetchURL, $0.pushURL] } }
        if let match = remotes.first(where: { $0.name == remote }) { return [match.fetchURL, match.pushURL] }
        return [remote]
    }

    func hasHead() async throws -> Bool {
        let output = try await executor.run(["rev-parse", "--verify", "-q", "HEAD"], acceptedExitCodes: [0, 1])
        return output.exitCode == 0
    }
}

/// Запуск git в каталоге репозитория: окружение, общие флаги, классификация ошибок.
struct GitExecutor: Sendable {
    let executableURL: URL
    let directory: URL
    let environment: GitEnvironment
    /// Запасной источник учётных данных сетевых команд по https (`runNetwork`).
    var credentials: (any RemoteCredentialProviding)? = nil
    let runner = ProcessRunner()

    /// Флаги перед подкомандой: пути без экранирования и без шаблонов pathspec.
    static let globalArguments = ["-c", "core.quotepath=false", "--literal-pathspecs"]

    /// `literalPathspecs: false` — для команд, которые не принимают pathspec magic
    /// (`check-ignore`: пути в нём не шаблоны и так).
    @discardableResult
    func run(
        _ arguments: [String], stdin: [UInt8]? = nil, acceptedExitCodes: Set<Int32> = [0],
        literalPathspecs: Bool = true, environmentOverrides: [String: String] = [:]
    ) async throws -> ProcessOutput {
        let global = literalPathspecs ? Self.globalArguments : Self.globalArguments.filter { $0 != "--literal-pathspecs" }
        let output: ProcessOutput
        do {
            output = try await runner.run(
                executable: executableURL, arguments: global + arguments,
                currentDirectory: directory,
                environment: (await environment.resolved()).merging(environmentOverrides) { $1 }, stdin: stdin)
        } catch let failure as ProcessRunner.Failure {
            if case .launchFailed(let reason) = failure {
                if FileManager.default.fileExists(atPath: directory.path) {
                    throw GitError(kind: .executableNotFound, arguments: arguments, exitCode: -1, message: reason)
                }
                throw GitError(kind: .notARepository, arguments: arguments, exitCode: -1, message: reason)
            }
            throw failure
        }
        guard acceptedExitCodes.contains(output.exitCode) else {
            throw GitErrorClassifier.classify(
                arguments: arguments, exitCode: output.exitCode, stdout: output.stdout.utf8String,
                stderr: output.stderr.utf8String)
        }
        return output
    }

    /// Сетевая команда (push, fetch, pull, clone, ls-remote): при наличии учётных данных для
    /// https-адресов `remoteURLs` git получает `GIT_ASKPASS` (`GitAskPass`); временный скрипт
    /// удаляется после завершения процесса.
    @discardableResult
    func runNetwork(_ arguments: [String], remoteURLs: [String]) async throws -> ProcessOutput {
        guard let credentials,
            let askPass = try await GitAskPass.prepare(remoteURLs: remoteURLs, provider: credentials)
        else { return try await run(arguments) }
        defer { askPass.remove() }
        return try await run(arguments, environmentOverrides: askPass.environment)
    }
}
