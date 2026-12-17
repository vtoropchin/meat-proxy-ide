import Testing
@testable import Core

@Suite struct ProjectAvatarTests {
    @Test(arguments: [
        ("meat-proxy", "MP"),
        ("meat_proxy", "MP"),
        ("meat.proxy", "MP"),
        ("meat proxy", "MP"),
        ("MeatProxyIDE", "MP"),
        ("meatProxy", "MP"),
        ("IDETools", "IT"),
        ("alpha-beta-gamma", "AB"),
        ("solo", "SO"),
        ("x", "X"),
        (".dotfiles", "DO"),
        ("--", "?"),
        ("", "?"),
        ("проект-два", "ПД"),
    ])
    func initials(name: String, expected: String) {
        #expect(ProjectAvatar.initials(of: name) == expected)
    }

    @Test func colorIndexIsStableAcrossRuns() {
        // Значения зафиксированы: FNV-1a по UTF-8 пути, без случайного зерна `Hasher`.
        #expect(ProjectAvatar.colorIndex(forPath: "", count: 1000) == Int(UInt64(0xcbf29ce484222325) % 1000))
        #expect(ProjectAvatar.colorIndex(forPath: "a", count: 1000) == Int(UInt64(0xaf63dc4c8601ec8c) % 1000))
    }

    @Test func colorIndexIsInRange() {
        for path in ["/a", "/Users/me/x", "/tmp/проект", "/"] {
            let index = ProjectAvatar.colorIndex(forPath: path, count: 8)
            #expect((0..<8).contains(index))
        }
    }
}

@Suite struct ProjectMenuTests {
    private let a = ProjectLocation(path: "/Users/me/dev/alpha")
    private let b = ProjectLocation(path: "/Users/me/beta")
    private let c = ProjectLocation(path: "/srv/gamma")
    private let d = ProjectLocation(path: "/srv/delta")

    private func sections(
        current: ProjectLocation, open: [ProjectLocation], recent: [ProjectLocation]
    ) -> [ProjectMenu.Section] {
        ProjectMenu.sections(current: current, open: open, recent: recent, homeDirectory: "/Users/me")
    }

    @Test func openAndRecentSectionsInOrder() {
        let result = sections(current: b, open: [a, b], recent: [c, a, d, b])
        #expect(result.map(\.kind) == [.open, .recent])
        #expect(result[0].items.map(\.project) == [a, b])
        #expect(result[1].items.map(\.project) == [c, d])
    }

    @Test func onlyCurrentIsMarked() {
        let result = sections(current: b, open: [a, b], recent: [c])
        #expect(result[0].items.map(\.isCurrent) == [false, true])
        #expect(result[1].items.map(\.isCurrent) == [false])
    }

    @Test func emptyRecentSectionIsOmitted() {
        let result = sections(current: a, open: [a], recent: [a])
        #expect(result.map(\.kind) == [.open])
    }

    @Test func emptyOpenSectionIsOmitted() {
        let result = sections(current: a, open: [], recent: [c])
        #expect(result.map(\.kind) == [.recent])
    }

    @Test func nothingToShow() {
        #expect(sections(current: a, open: [], recent: []).isEmpty)
    }

    @Test func sectionTitles() {
        let result = sections(current: a, open: [a], recent: [c])
        #expect(result.map(\.title) == ["Open Projects", "Recent Projects"])
    }

    @Test func itemShowsNameAndAbbreviatedPath() {
        let item = sections(current: a, open: [a], recent: [])[0].items[0]
        #expect(item.name == "alpha")
        #expect(item.displayPath == "~/dev/alpha")
    }

    @Test(arguments: [
        ("/Users/me", "~"),
        ("/Users/me/beta", "~/beta"),
        ("/Users/mee/beta", "/Users/mee/beta"),
        ("/srv/gamma", "/srv/gamma"),
    ])
    func homeAbbreviation(path: String, expected: String) {
        #expect(ProjectMenu.abbreviate(path, homeDirectory: "/Users/me") == expected)
    }

    @Test func emptyHomeDoesNotAbbreviate() {
        #expect(ProjectMenu.abbreviate("/srv/x", homeDirectory: "") == "/srv/x")
    }
}
