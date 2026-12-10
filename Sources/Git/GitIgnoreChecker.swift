import Core
import Foundation

/// Правила игнорирования через git CLI: точно как сам git (вложенные .gitignore,
/// info/exclude, core.excludesFile, отслеживаемые файлы).
extension GitRepositoryClient: IgnoreChecking {
    public func ignoredPaths(_ paths: [RepoPath]) async throws -> Set<RepoPath> {
        var remaining = paths
        // Путь внутри подмодуля git отвергает для всей команды («is in submodule»): такие пути
        // убираются (их игнорирует не этот репозиторий) и проверка повторяется без них.
        for _ in 0 ..< 32 {
            guard !remaining.isEmpty else { return [] }
            do {
                return try await checkIgnore(remaining)
            } catch let error as GitError {
                guard let submodule = Self.submodule(in: error.message) else { throw error }
                let prefix = submodule.hasSuffix("/") ? submodule : submodule + "/"
                let before = remaining.count
                remaining.removeAll { $0.rawValue.hasPrefix(prefix) || $0.rawValue == submodule }
                guard remaining.count < before else { throw error }
            }
        }
        throw GitError(kind: .commandFailed, arguments: ["check-ignore"], message: "too many submodules in one batch")
    }

    private func checkIgnore(_ paths: [RepoPath]) async throws -> Set<RepoPath> {
        var input: [UInt8] = []
        var original: [String: RepoPath] = [:]
        for path in paths {
            let argument = Self.pathspec(for: path.rawValue)
            original[argument] = path
            input.append(contentsOf: argument.utf8)
            input.append(0)
        }
        // check-ignore не принимает --literal-pathspecs; магия pathspec (`:!x`, `:/x`)
        // отключается префиксом `./`, который git снимает. Код 1 — ни один путь не
        // игнорируется. Отслеживаемый файл не считается игнорируемым, даже если подходит
        // под шаблон (индекс учитывается).
        let output = try await executor.run(
            ["--no-optional-locks", "check-ignore", "-z", "--stdin"], stdin: input,
            acceptedExitCodes: [0, 1], literalPathspecs: false)
        return Set(GitText.nulFields(output.stdout).map { field in
            let text = field.utf8String
            return original[text] ?? original["./" + text] ?? RepoPath(text)
        })
    }

    static func pathspec(for path: String) -> String {
        path.hasPrefix(":") ? "./" + path : path
    }

    /// Имя подмодуля из `fatal: Pathspec 'sub/f' is in submodule 'sub'`.
    static func submodule(in message: String) -> String? {
        guard let range = message.range(of: "is in submodule '") else { return nil }
        let rest = message[range.upperBound...]
        guard let end = rest.firstIndex(of: "'") else { return nil }
        let name = String(rest[..<end])
        return name.isEmpty ? nil : name
    }
}

/// Раскладка служебных каталогов git и шум, который git пишет сам.
extension GitRepositoryClient: MetadataLayoutReading {
    public func metadataLayout() async throws -> MetadataLayout {
        let output = try await executor.run(["rev-parse", "--path-format=absolute", "--git-dir", "--git-common-dir"])
        var directories: [String] = []
        for line in GitText.lines(output.stdout) {
            // realpath, а не resolvingSymlinksInPath: тот срезает /private у /private/var,
            // а FSEvents сообщает полный путь.
            let real = Self.realPath(line.utf8String) ?? line.utf8String
            if !directories.contains(real) { directories.append(real) }
        }
        return Self.layout(directories: directories)
    }

    /// Шум git: объекты, журналы ссылок, хуки, LFS, демон fsmonitor, служебные каталоги
    /// подмодулей и других worktree, блокировки и временные файлы атомарной записи,
    /// FETCH_HEAD/ORIG_HEAD и прочее, что не меняет status, ветки и состояние операции.
    static func layout(directories: [String]) -> MetadataLayout {
        MetadataLayout(
            directories: directories, nestedMarker: ".git",
            noiseSubdirectories: ["objects", "logs", "hooks", "lfs", "fsmonitor--daemon", "worktrees"],
            nestedContainers: ["modules"],
            noiseRootFiles: ["FETCH_HEAD", "COMMIT_EDITMSG", "ORIG_HEAD", "gc.pid", "gc.log", "description"],
            noiseNamePrefixes: ["tmp_"], noiseNameSuffixes: [".lock", ".tmp"])
    }

    private static func realPath(_ path: String) -> String? {
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }
}
