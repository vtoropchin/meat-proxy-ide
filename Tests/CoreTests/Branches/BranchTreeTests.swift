import Testing
@testable import Core

private func ref(_ name: String, head: Bool = false) -> Ref {
    let kind: Ref.Kind = name.hasPrefix("refs/heads/") ? .localBranch : .remoteBranch
    return Ref(fullName: name, kind: kind, target: ObjectID("aaa"), isHead: head)
}

private let refs = [
    ref("refs/heads/feat/api/login", head: true),
    ref("refs/heads/feat/api/logout"),
    ref("refs/heads/feat/ui"),
    ref("refs/heads/bugfix/one"),
    ref("refs/heads/Bugfix2/two"),
    ref("refs/heads/zeta"),
    ref("refs/heads/Alpha"),
    ref("refs/remotes/origin/main"),
    ref("refs/remotes/origin/feat/api/login"),
    ref("refs/remotes/origin/HEAD"),
    ref("refs/remotes/upstream/dev"),
]

/// Строки показа в виде `отступ + подпись`: папки — со слэшем и знаком раскрытия.
private func describe(_ rows: [BranchTreeRow]) -> [String] {
    rows.map { row in
        let indent = String(repeating: "  ", count: row.depth)
        switch row.content {
        case .folder(let isExpanded): return "\(indent)\(isExpanded ? "v" : ">") \(row.title)/"
        case .branch: return "\(indent)\(row.title)"
        }
    }
}

private func sections(filter: String = "", expansion: [String: Bool] = [:]) -> [BranchTreeSection] {
    BranchTreeSection.sections(refs: refs, filter: filter, expansion: expansion)
}

@Suite struct BranchTreeTests {
    @Test func localSectionShowsCurrentFirstThenFoldersThenBranches() {
        let local = sections()[0]
        #expect(local.title == "Local")
        #expect(describe(local.rows) == [
            "feat/api/login",
            "> bugfix/", "> Bugfix2/",
            "v feat/",
            "  v api/",
            "    logout",
            "  ui",
            "Alpha", "zeta",
        ])
    }

    @Test func remoteSectionHasRemoteAsTopFolder() {
        let remote = sections()[1]
        #expect(remote.title == "Remote")
        #expect(describe(remote.rows) == ["> origin/", "> upstream/"])
        let expanded = sections(expansion: [
            "folder:remote:origin": true, "folder:remote:origin/feat": true, "folder:remote:origin/feat/api": true,
        ])[1]
        #expect(describe(expanded.rows) == [
            "v origin/", "  v feat/", "    v api/", "      login", "  main", "> upstream/",
        ])
    }

    @Test func currentBranchIsNotDuplicatedInTree() {
        let ids = sections(expansion: ["folder:local:feat/api": true]).flatMap(\.rows).map(\.id)
        #expect(ids.filter { $0 == "refs/heads/feat/api/login" }.count == 1)
    }

    @Test func onlyAncestorsOfCurrentBranchAreExpandedByDefault() {
        let folders = sections().flatMap(\.rows).filter(\.isFolder)
        let expanded = folders.filter(\.isExpanded).map(\.id)
        #expect(expanded == ["folder:local:feat", "folder:local:feat/api"])
    }

    @Test func userChoiceOverridesDefaultExpansion() {
        let rows = sections(expansion: ["folder:local:feat": false, "folder:local:bugfix": true])[0].rows
        #expect(describe(rows) == [
            "feat/api/login", "v bugfix/", "  one", "> Bugfix2/", "> feat/", "Alpha", "zeta",
        ])
    }

    @Test func filterShowsMatchesWithForcedExpandedAncestors() {
        let result = sections(filter: "bugfix/o", expansion: ["folder:local:bugfix": false])
        #expect(result.map(\.title) == ["Local"])
        #expect(describe(result[0].rows) == ["v bugfix/", "  one"])
    }

    @Test func filterMatchesFullNameIncludingRemote() {
        let result = sections(filter: "api/log")
        #expect(describe(result[0].rows) == ["feat/api/login", "v feat/", "  v api/", "    logout"])
        #expect(describe(result[1].rows) == ["v origin/", "  v feat/", "    v api/", "      login"])
    }

    @Test func emptyResultHasNoSections() {
        #expect(sections(filter: "nothing-at-all").isEmpty)
    }

    @Test func rowsKnowTheirParentFolder() {
        let rows = sections(expansion: ["folder:remote:origin": true])[1].rows
        #expect(rows[0].parentID == nil)
        #expect(rows.first { $0.title == "main" }?.parentID == "folder:remote:origin")
        let local = sections()[0].rows
        #expect(local.first { $0.title == "logout" }?.parentID == "folder:local:feat/api")
        #expect(local[0].parentID == nil)
    }

    @Test func detachedHeadExpandsNothing() {
        let detached = BranchTreeSection.sections(refs: [ref("refs/heads/a/b")], filter: "", expansion: [:])
        #expect(describe(detached[0].rows) == ["> a/"])
    }
}
