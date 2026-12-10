import Foundation
import Git
import Testing

@Suite struct GitCLITests {
    @Test func defaultsToSystemGit() {
        #expect(GitCLI().executableURL.path == "/usr/bin/git")
    }

    @Test func acceptsCustomExecutable() {
        let url = URL(fileURLWithPath: "/opt/homebrew/bin/git")
        #expect(GitCLI(executableURL: url).executableURL == url)
    }
}
