import Core
import FileSystem
import Testing

@Suite struct FolderWatchingRulesTests {
    private let rules = FolderWatchingRules()

    @Test func ignoresVersionControlMetadataOnly() async throws {
        let paths: [RepoPath] = [".git/HEAD", "sub/.hg/store", ".svn/entries", "a.txt", "node_modules/x.js", ".gitignore"]
        let ignored = try await rules.ignoredPaths(paths)
        #expect(ignored == [".git/HEAD", "sub/.hg/store", ".svn/entries"])
    }
}
