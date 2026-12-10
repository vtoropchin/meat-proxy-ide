import Core
import Testing

@Suite struct RecentProjectsTests {
    @Test func touchMovesProjectToFront() {
        var recent = RecentProjects([loc("/a"), loc("/b")])
        recent.touch(loc("/b"))
        #expect(recent.items == [loc("/b"), loc("/a")])
    }

    @Test func touchAddsNewProjectFirst() {
        var recent = RecentProjects([loc("/a")])
        recent.touch(loc("/c"))
        #expect(recent.items == [loc("/c"), loc("/a")])
    }

    @Test func listIsCappedAtLimit() {
        var recent = RecentProjects([loc("/a"), loc("/b")], limit: 2)
        recent.touch(loc("/c"))
        #expect(recent.items == [loc("/c"), loc("/a")])
    }

    @Test func loadingDropsDuplicatesAndOverflow() {
        let recent = RecentProjects([loc("/a"), loc("/a"), loc("/b"), loc("/c")], limit: 2)
        #expect(recent.items == [loc("/a"), loc("/b")])
    }

    @Test func removeDropsProject() {
        var recent = RecentProjects([loc("/a"), loc("/b")])
        recent.remove(loc("/a"))
        #expect(recent.items == [loc("/b")])
    }

    @Test func projectNameIsLastPathComponent() {
        #expect(loc("/Users/me/src/app/").name == "app")
        #expect(loc("/").name == "/")
    }
}

@Suite struct CloneRequestTests {
    @Test(arguments: [
        ("https://github.com/owner/repo.git", "repo"),
        ("https://github.com/owner/repo", "repo"),
        ("https://github.com/owner/repo/", "repo"),
        ("git@github.com:owner/repo.git", "repo"),
        ("git@host:repo.git", "repo"),
        ("ssh://git@host:22/owner/repo.git/", "repo"),
        ("/local/path/repo.git", "repo"),
    ])
    func directoryNameFollowsGitClone(url: String, expected: String) {
        #expect(CloneRequest(remoteURL: url, parentDirectory: "/p").directoryName == expected)
    }

    @Test(arguments: ["", "   ", "/", ".git", "https://host/.."])
    func unusableURLHasNoDirectoryName(url: String) {
        #expect(CloneRequest(remoteURL: url, parentDirectory: "/p").directoryName == nil)
    }

    @Test func destinationJoinsParentAndName() {
        let request = CloneRequest(remoteURL: " https://h/o/repo.git ", parentDirectory: "/src/")
        #expect(request.remoteURL == "https://h/o/repo.git")
        #expect(request.destination == loc("/src/repo"))
    }
}
