import Core
import Testing

@Suite struct FileOperationRulesTests {
    @Test(arguments: ["", ".", "..", "a/b", "/", "dir/"])
    func invalidNamesAreRejected(_ name: String) {
        #expect(FileOperationRules.nameError(name) != nil)
    }

    @Test(arguments: ["a", "a.txt", ".env", "with space", "файл.swift", "...", "a..b"])
    func validNamesAreAccepted(_ name: String) {
        #expect(FileOperationRules.nameError(name) == nil)
    }

    @Test func selectionDropsDescendantsAndDuplicates() {
        let paths: [RepoPath] = ["src/a.swift", "src", "src/deep/b.swift", "srcx/c.swift", "README.md", "README.md"]
        #expect(FileOperationRules.normalized(paths) == ["src", "srcx/c.swift", "README.md"])
    }

    @Test func selectionKeepsOrderOfIndependentPaths() {
        #expect(FileOperationRules.normalized(["b", "a"]) == ["b", "a"])
    }

    @Test(arguments: [
        ("a.txt", false, ["a copy.txt", "a copy 2.txt", "a copy 3.txt"]),
        ("Makefile", false, ["Makefile copy", "Makefile copy 2", "Makefile copy 3"]),
        (".env", false, [".env copy", ".env copy 2", ".env copy 3"]),
        ("a.tar.gz", false, ["a.tar copy.gz", "a.tar copy 2.gz", "a.tar copy 3.gz"]),
        ("lib.d", true, ["lib.d copy", "lib.d copy 2", "lib.d copy 3"]),
        ("a copy.txt", false, ["a copy.txt", "a copy 2.txt", "a copy 3.txt"]),
        ("a copy 7.txt", false, ["a copy.txt", "a copy 2.txt", "a copy 3.txt"]),
    ])
    func copyNamesFollowFinder(_ name: String, _ isDirectory: Bool, _ expected: [String]) {
        let candidates = (1...3).map { FileOperationRules.copyName(for: name, isDirectory: isDirectory, number: $0) }
        #expect(candidates == expected)
    }

    @Test func joiningAndSplittingRepoPaths() {
        #expect(FileOperationRules.child(of: "", named: "a") == "a")
        #expect(FileOperationRules.child(of: "src", named: "a") == "src/a")
        #expect(FileOperationRules.parent(of: "src/x/a") == "src/x")
        #expect(FileOperationRules.parent(of: "a") == "")
    }

    @Test(arguments: [
        ("", ""), (".", ""), ("src", "src"), ("src/", "src"), ("./src/a", "src/a"), ("  src  ", "src"),
        ("/r/src", "src"), ("/r", ""),
    ])
    func typedDirectoryIsRelativeToTheRoot(_ typed: String, _ expected: String) {
        #expect(FileOperationRules.directory(typed: typed, root: RepositoryRoot(path: "/r")) == RepoPath(expected))
    }

    @Test(arguments: ["..", "src/../..", "/elsewhere", "/rx/src", "~/x", "a/../b"])
    func typedDirectoryOutsideTheRootIsRejected(_ typed: String) {
        #expect(FileOperationRules.directory(typed: typed, root: RepositoryRoot(path: "/r")) == nil)
    }
}

@MainActor
@Suite struct OpenFilesMonitorRetrackTests {
    private struct Disk: FileContentReading {
        let files: [String: [UInt8]]
        func contents(atPath path: String) async throws -> [UInt8]? { files[path] }
    }

    @Test func aRetrackedFileIsCheckedAtItsNewPath() async {
        let monitor = OpenFilesMonitor(root: RepositoryRoot(path: "/r"), reader: Disk(files: ["/r/b": [2]]))
        monitor.track("a", diskContent: [1])
        monitor.setUnsavedChanges(true, for: "a")
        monitor.retrack(from: "a", to: "b")
        #expect(monitor.trackedPaths == ["b"])
        await monitor.process(changed: ["b"], rescanAll: false)
        #expect(monitor.conflicts == [OpenFileConflict(path: "b", kind: .modified)])
    }

    @Test func aDeletionNoticedBeforeTheRetrackIsDropped() async {
        let monitor = OpenFilesMonitor(root: RepositoryRoot(path: "/r"), reader: Disk(files: [:]))
        monitor.track("a", diskContent: [1])
        monitor.setUnsavedChanges(true, for: "a")
        await monitor.process(changed: ["a"], rescanAll: false)
        #expect(monitor.conflicts == [OpenFileConflict(path: "a", kind: .deleted)])
        monitor.retrack(from: "a", to: "b")
        #expect(monitor.conflicts.isEmpty)
    }
}
