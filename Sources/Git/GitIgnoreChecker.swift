import Core
import Foundation

/// Правила игнорирования и служебные каталоги через git CLI: точно как сам git
/// (вложенные .gitignore, info/exclude, core.excludesFile, отслеживаемые файлы).
extension GitRepositoryClient: IgnoreChecking {
    public func ignoredPaths(_ paths: [RepoPath]) async throws -> Set<RepoPath> {
        guard !paths.isEmpty else { return [] }
        var input: [UInt8] = []
        for path in paths {
            input.append(contentsOf: path.rawValue.utf8)
            input.append(0)
        }
        // Код 1 — ни один путь не игнорируется. Индекс учитывается: отслеживаемый файл
        // не считается игнорируемым, даже если подходит под шаблон.
        let output = try await executor.run(
            ["--no-optional-locks", "check-ignore", "-z", "--stdin"], stdin: input,
            acceptedExitCodes: [0, 1], literalPathspecs: false)
        return Set(GitText.nulFields(output.stdout).map { RepoPath($0.utf8String) })
    }

    public func metadataDirectories() async throws -> [String] {
        let output = try await executor.run(["rev-parse", "--path-format=absolute", "--git-dir", "--git-common-dir"])
        var directories: [String] = []
        for line in GitText.lines(output.stdout) {
            // realpath, а не resolvingSymlinksInPath: тот срезает /private у /private/var,
            // а FSEvents сообщает полный путь.
            let real = Self.realPath(line.utf8String) ?? line.utf8String
            if !directories.contains(real) { directories.append(real) }
        }
        return directories
    }

    private static func realPath(_ path: String) -> String? {
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }
}
