import Core
import Testing

@MainActor
private final class MemoryStore: CommitFileListViewModeStore {
    var saved: CommitFileListViewMode?
    func loadMode() -> CommitFileListViewMode? { saved }
    func saveMode(_ mode: CommitFileListViewMode) { saved = mode }
}

@MainActor
@Suite struct CommitFileListViewModeModelTests {
    @Test func treeByDefault() {
        #expect(CommitFileListViewModeModel().mode == .tree)
        #expect(CommitFileListViewModeModel(store: MemoryStore()).mode == .tree)
    }

    @Test func toggleIsSavedAndRestored() {
        let store = MemoryStore()
        let model = CommitFileListViewModeModel(store: store)
        model.toggle()
        #expect(model.mode == .list && store.saved == .list)
        #expect(CommitFileListViewModeModel(store: store).mode == .list)
        model.toggle()
        #expect(store.saved == .tree)
    }
}

@Suite struct CommitFileTreeTests {
    private let nodes = CommitFileTree.build(
        ["README.md", "src/z.swift", "src/core/a.swift", "src/core/b.swift", "docs/x.md"].map {
            CommitFile(path: RepoPath(stringLiteral: $0), change: .modified)
        })

    private func describe(_ rows: [CommitFileRow]) -> [String] {
        rows.map { row in
            let indent = String(repeating: "  ", count: row.depth)
            switch row.kind {
            case .group(let group, _, _): return indent + group.title
            case .directory(_, let title, let isExpanded): return indent + (isExpanded ? "- " : "+ ") + title
            case .file(let file): return indent + file.path.rawValue
            }
        }
    }

    @Test func expandedRowsShowAllFilesDirectoriesFirst() {
        #expect(describe(CommitFileTree.rows(nodes, collapsed: [])) == [
            "- docs", "  docs/x.md",
            "- src", "  - core", "    src/core/a.swift", "    src/core/b.swift", "  src/z.swift",
            "README.md",
        ])
    }

    @Test func collapsedDirectoryHidesItsContent() {
        #expect(describe(CommitFileTree.rows(nodes, collapsed: ["src"])) == [
            "- docs", "  docs/x.md", "+ src", "README.md",
        ])
    }

    @Test func renamedFileIsPlacedByNewPath() {
        let renamed = CommitFileTree.build([CommitFile(path: "new/n.txt", oldPath: "old/o.txt", change: .renamed)])
        #expect(describe(CommitFileTree.rows(renamed, collapsed: [])) == ["- new", "  new/n.txt"])
    }

    @Test func neighborsFollowVisibleFiles() {
        func next(_ path: RepoPath, _ collapsed: Set<String> = []) -> RepoPath? {
            CommitFileTree.neighbor(
                of: path, all: CommitFileTree.rows(nodes, collapsed: []),
                visible: CommitFileTree.rows(nodes, collapsed: collapsed), direction: .forward)
        }
        func previous(_ path: RepoPath, _ collapsed: Set<String> = []) -> RepoPath? {
            CommitFileTree.neighbor(
                of: path, all: CommitFileTree.rows(nodes, collapsed: []),
                visible: CommitFileTree.rows(nodes, collapsed: collapsed), direction: .backward)
        }
        #expect(next("docs/x.md") == "src/core/a.swift")
        #expect(next("src/core/b.swift") == "src/z.swift")
        #expect(next("src/z.swift") == "README.md")
        #expect(next("README.md") == nil)
        #expect(previous("src/core/a.swift") == "docs/x.md")
        #expect(previous("docs/x.md") == nil)
        #expect(next("docs/x.md", ["src/core"]) == "src/z.swift")
        #expect(next("docs/x.md", ["src"]) == "README.md")
        // Текущий файл сам скрыт: сосед ищется от его места в дереве.
        #expect(next("src/core/a.swift", ["src"]) == "README.md")
        #expect(previous("src/core/a.swift", ["src"]) == "docs/x.md")
        #expect(next("nope.txt") == nil)
    }
}
