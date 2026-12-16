import Core

/// Правила наблюдения за папкой без git: ничего не игнорируется, служебных каталогов нет.
///
/// `.git`, `.hg`, `.svn` считаются служебными вложенными каталогами: события внутри них
/// (внешний `git init`, чужие VCS) подписчикам не нужны.
public struct FolderWatchingRules: IgnoreChecking, MetadataLayoutReading {
    public init() {}

    public func ignoredPaths(_ paths: [RepoPath]) async throws -> Set<RepoPath> {
        Set(paths.filter { path in
            path.rawValue.split(separator: "/").contains { Self.metadataNames.contains(String($0)) }
        })
    }

    public func metadataLayout() async throws -> MetadataLayout {
        MetadataLayout(directories: [], nestedMarker: ".git")
    }

    /// Имена служебных каталогов систем контроля версий.
    public static let metadataNames: Set<String> = [".git", ".hg", ".svn"]
}
