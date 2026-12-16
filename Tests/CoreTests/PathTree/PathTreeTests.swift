import Core
import Testing

@Suite struct PathTreeTests {
    private func describe(_ nodes: [PathTree.Node<RepoPath>], indent: String = "") -> [String] {
        nodes.flatMap { node -> [String] in
            switch node {
            case .directory(let directory):
                ["\(indent)\(directory.title)/ [\(directory.path)]"] + describe(directory.children, indent: indent + "  ")
            case .file(let name, let leaf):
                ["\(indent)\(name) = \(leaf.rawValue)"]
            }
        }
    }

    private func build(_ paths: [RepoPath]) -> [String] {
        describe(PathTree.build(paths) { $0 })
    }

    @Test func emptyInput() {
        #expect(build([]).isEmpty)
    }

    @Test func compressesSingleDirectoryChains() {
        #expect(build(["a/b/c/d.txt"]) == ["a/b/c/ [a/b/c]", "  d.txt = a/b/c/d.txt"])
    }

    @Test func directoriesBeforeFilesSortedIgnoringCase() {
        #expect(build(["z.txt", "B.txt", "a.txt", "src/y.swift", "Docs/x.md"]) == [
            "Docs/ [Docs]", "  x.md = Docs/x.md",
            "src/ [src]", "  y.swift = src/y.swift",
            "a.txt = a.txt", "B.txt = B.txt", "z.txt = z.txt",
        ])
    }

    @Test func chainStopsAtBranchingAndAtFiles() {
        #expect(build(["s/core/a.swift", "s/ui/deep/x/b.swift", "s/ui/deep/x/c.swift"]) == [
            "s/ [s]", "  core/ [s/core]", "    a.swift = s/core/a.swift",
            "  ui/deep/x/ [s/ui/deep/x]", "    b.swift = s/ui/deep/x/b.swift", "    c.swift = s/ui/deep/x/c.swift",
        ])
        #expect(build(["s/own.swift", "s/t/a.swift"]) == [
            "s/ [s]", "  t/ [s/t]", "    a.swift = s/t/a.swift", "  own.swift = s/own.swift",
        ])
    }
}
