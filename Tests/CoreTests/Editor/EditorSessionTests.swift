import Core
import Testing

/// Файлы в памяти: содержимое, ошибки и журнал записей.
private actor FakeFiles: TextFileAccess {
    var files: [RepoPath: [UInt8]] = [:]
    var writes: [(RepoPath, [UInt8])] = []
    var failWrite: EditorFileError?
    var reads = 0

    func set(_ path: RepoPath, _ text: String) { files[path] = Array(text.utf8) }
    func setWriteFailure(_ error: EditorFileError?) { failWrite = error }

    func read(_ path: RepoPath, maxBytes: Int) async throws(EditorFileError) -> FileReadResult {
        reads += 1
        guard let bytes = files[path] else { throw EditorFileError(kind: .notFound, message: "нет файла") }
        return bytes.count > maxBytes ? .tooLarge(size: bytes.count) : .content(bytes)
    }

    func write(_ bytes: [UInt8], to path: RepoPath) async throws(EditorFileError) {
        if let failWrite { throw failWrite }
        files[path] = bytes
        writes.append((path, bytes))
    }
}

/// HEAD в памяти.
private struct FakeHead: DiffReading {
    var files: [RepoPath: String]

    func diff(_ target: DiffTarget, paths: [RepoPath], contextLines: Int) async throws -> [FileDiff] { [] }
    func content(of path: RepoPath, at version: FileVersion) async throws -> [UInt8] {
        guard version == .head, let text = files[path] else { throw GitError(kind: .commandFailed) }
        return Array(text.utf8)
    }
}

/// Подсветка: весь текст — один спан.
private struct EchoHighlighter: SyntaxHighlighting {
    func highlight(_ text: String, path: RepoPath) async -> [SyntaxSpan] {
        [SyntaxSpan(range: 0..<text.utf16.count, kind: .keyword)]
    }
}

@MainActor
private final class RecordingObserver: OpenDocumentsObserver {
    var events: [String] = []
    func editorDidOpen(_ path: RepoPath, diskContent: [UInt8]?) {
        events.append("open \(path) \(diskContent.map { String(decoding: $0, as: UTF8.self) } ?? "nil")")
    }
    func editorDidClose(_ path: RepoPath) { events.append("close \(path)") }
    func editorDidChangeUnsavedState(_ path: RepoPath, hasUnsavedChanges: Bool) {
        events.append("dirty \(path) \(hasUnsavedChanges)")
    }
    func editorDidMove(from source: RepoPath, to destination: RepoPath) {
        events.append("move \(source) \(destination)")
    }
    func editorDidSave(_ path: RepoPath, content: [UInt8]) {
        events.append("save \(path) \(String(decoding: content, as: UTF8.self))")
    }
}

@MainActor
@Suite struct EditorSessionTests {
    private let files = FakeFiles()

    private func session(head: [RepoPath: String] = [:]) -> EditorSession {
        EditorSession(files: files, baseline: FakeHead(files: head), policy: TextDecodingPolicy(readOnlyThreshold: 50, maxBytes: 100))
    }

    @Test func relocatedTabReportsTheMoveToTheObserver() async {
        await files.set("src/a.swift", "a")
        let observer = RecordingObserver()
        let editor = EditorSession(files: files, baseline: nil, observer: observer)
        await editor.open("src/a.swift")
        editor.relocateTabs(from: "src", to: "lib")
        #expect(observer.events == ["open src/a.swift a", "move src/a.swift lib/a.swift"])
        #expect(editor.tabs == [.file("lib/a.swift")])
    }

    @Test func canOpenChecksExistenceWithoutLoadingTheFile() async {
        await files.set("a.swift", "a")
        let editor = session()
        #expect(await editor.canOpen("a.swift"))
        #expect(!(await editor.canOpen("gone.swift")))
        #expect(editor.documents.isEmpty)
        await editor.open("a.swift")
        #expect(await editor.canOpen("a.swift"))
    }

    @Test func openAtPositionRevealsLineInPermanentTab() async {
        await files.set("a.swift", "1\n2\n3")
        let editor = session()
        await editor.open("a.swift", at: TextPosition(line: 3))
        #expect(editor.selectedPath == "a.swift")
        #expect(editor.documents.map(\.path) == ["a.swift"])
    }

    @Test func openCreatesSelectedTabAndReusesIt() async {
        await files.set("a.swift", "a")
        await files.set("b.swift", "b")
        let editor = session()
        await editor.open("a.swift")
        await editor.open("b.swift")
        await editor.open("a.swift")
        #expect(editor.documents.map(\.path) == ["a.swift", "b.swift"])
        #expect(editor.selectedPath == "a.swift")
        #expect(editor.selected?.loadedText == "a")
        #expect(await files.reads == 2)
    }

    @Test func concurrentOpensOfOneFileMakeOneTab() async {
        await files.set("a.swift", "a")
        let editor = session()
        async let first: Void = editor.open("a.swift")
        async let second: Void = editor.open("a.swift")
        _ = await (first, second)
        #expect(editor.documents.count == 1)
    }

    @Test func openFailureIsReportedWithoutTab() async {
        let editor = session()
        await editor.open("missing.txt")
        #expect(editor.documents.isEmpty)
        #expect(editor.openFailure?.path == "missing.txt")
        #expect(editor.openFailure?.error.kind == .notFound)
    }

    @Test func openAtPositionRequestsReveal() async throws {
        await files.set("a.swift", "1\n2\n3")
        let editor = session()
        await editor.open("a.swift", at: TextPosition(line: 3))
        let request = try #require(editor.selected?.revealRequest)
        #expect(request.position == TextPosition(line: 3))
        editor.didReveal(request, in: "a.swift")
        #expect(editor.selected?.revealRequest == nil)
        // Повтор той же позиции — новый запрос.
        await editor.open("a.swift", at: TextPosition(line: 3))
        #expect(editor.selected?.revealRequest?.id != request.id)
    }

    @Test func closeSelectsNeighbour() async {
        for name in ["a", "b", "c"] { await files.set(RepoPath(name), name) }
        let editor = session()
        for name in ["a", "b", "c"] { await editor.open(RepoPath(name)) }
        editor.select("b")
        editor.close("b")
        #expect(editor.selectedPath == "c")
        editor.close("c")
        #expect(editor.selectedPath == "a")
        editor.close("a")
        #expect(editor.selectedPath == nil)
    }

    @Test func largeAndBinaryFilesAreNotEditable() async {
        await files.set("big.txt", String(repeating: "x", count: 60))
        await files.set("huge.txt", String(repeating: "x", count: 200))
        await files.set("bin", "a\u{0}b")
        let editor = session()
        let observer = RecordingObserver()
        editor.observer = observer
        await editor.open("big.txt")
        await editor.open("huge.txt")
        await editor.open("bin")
        // Слишком большой файл не сверяется с диском: наблюдатель о нём не знает.
        #expect(observer.events.map { $0.split(separator: " ").prefix(2).joined(separator: " ") } == ["open big.txt", "open bin"])
        #expect(editor.document(for: "big.txt")?.isEditable == false)
        #expect(editor.document(for: "big.txt")?.loadedText != nil)
        #expect(editor.document(for: "huge.txt")?.content == .unsupported(.tooLarge(size: 200)))
        #expect(editor.document(for: "bin")?.content == .unsupported(.binary))
        editor.markEdited("big.txt")
        #expect(editor.hasUnsavedChanges == false)
        #expect(await editor.save("big.txt") == false)
    }

    @Test func saveWritesBufferAndClearsDirtyFlag() async throws {
        await files.set("a.txt", "old")
        let editor = session()
        let observer = RecordingObserver()
        editor.observer = observer
        await editor.open("a.txt")
        let document = try #require(editor.selected)
        var buffer = "old"
        document.textSource = { buffer }
        buffer = "new"
        editor.markEdited("a.txt")
        editor.markEdited("a.txt")
        #expect(document.hasUnsavedChanges)
        #expect(await editor.save("a.txt"))
        #expect(!document.hasUnsavedChanges)
        #expect(document.loadedText == "new")
        #expect(await files.files["a.txt"] == Array("new".utf8))
        #expect(observer.events == ["open a.txt old", "dirty a.txt true", "save a.txt new", "dirty a.txt false"])
    }

    @Test func saveFailureKeepsChanges() async throws {
        await files.set("a.txt", "old")
        let editor = session()
        await editor.open("a.txt")
        let document = try #require(editor.selected)
        document.textSource = { "new" }
        editor.markEdited("a.txt")
        await files.setWriteFailure(EditorFileError(kind: .permissionDenied, message: "нет прав"))
        #expect(await editor.save("a.txt") == false)
        #expect(document.hasUnsavedChanges)
        #expect(document.saveError?.kind == .permissionDenied)
    }

    @Test func changeMarkersFollowHeadAndBuffer() async throws {
        await files.set("a.txt", "1\n2\n3\n")
        let editor = session(head: ["a.txt": "1\n2\n3\n"])
        await editor.open("a.txt")
        let document = try #require(editor.selected)
        #expect(document.changeMarkers.isEmpty)
        document.textSource = { "1\nX\n3\n" }
        await editor.updateChangeMarkers("a.txt")
        #expect(document.changeMarkers == [LineChangeMarker(kind: .modified, lines: 1..<2)])
    }

    @Test func fileNotInHeadHasNoMarkers() async throws {
        await files.set("new.txt", "a\nb\n")
        let editor = session()
        await editor.open("new.txt")
        #expect(editor.selected?.changeMarkers == [])
    }

    @Test func reloadFromDiskReplacesSnapshotAndDropsChanges() async throws {
        await files.set("a.txt", "old")
        let editor = session()
        await editor.open("a.txt")
        let document = try #require(editor.selected)
        editor.markEdited("a.txt")
        await editor.reloadFromDisk("a.txt", content: Array("disk".utf8))
        #expect(document.loadedText == "disk")
        #expect(document.contentVersion == 1)
        #expect(!document.hasUnsavedChanges)
    }

    @Test func closeResolvingUnsavedChoice() async throws {
        await files.set("a.txt", "old")
        let editor = session()
        await editor.open("a.txt")
        let document = try #require(editor.selected)
        document.textSource = { "new" }
        editor.markEdited("a.txt")
        #expect(await editor.close("a.txt", resolving: .cancel) == false)
        #expect(editor.documents.count == 1)
        await files.setWriteFailure(EditorFileError(kind: .other, message: "диск"))
        #expect(await editor.close("a.txt", resolving: .save) == false)
        #expect(editor.documents.count == 1)
        await files.setWriteFailure(nil)
        #expect(await editor.close("a.txt", resolving: .save))
        #expect(editor.documents.isEmpty)
        #expect(await files.files["a.txt"] == Array("new".utf8))
    }

    @Test func discardClosesWithoutWriting() async throws {
        await files.set("a.txt", "old")
        let editor = session()
        await editor.open("a.txt")
        editor.selected?.textSource = { "new" }
        editor.markEdited("a.txt")
        #expect(await editor.close("a.txt", resolving: .discard))
        #expect(await files.writes.isEmpty)
    }

    @Test func windowClosePolicy() async throws {
        await files.set("a.txt", "a")
        await files.set("b.txt", "b")
        let editor = session()
        await editor.open("a.txt")
        await editor.open("b.txt")
        editor.document(for: "b.txt")?.textSource = { "B" }
        editor.markEdited("b.txt")
        #expect(editor.unsavedDocuments.map(\.path) == ["b.txt"])
        #expect(await editor.resolveUnsavedForClosing(.cancel) == false)
        #expect(await editor.resolveUnsavedForClosing(.discard))
        #expect(await editor.resolveUnsavedForClosing(.save))
        #expect(editor.hasUnsavedChanges == false)
    }

    @Test func highlightsUseHighlighterAndCurrentText() async throws {
        await files.set("a.txt", "let")
        let editor = EditorSession(files: files, baseline: nil, highlighter: EchoHighlighter())
        await editor.open("a.txt")
        editor.selected?.textSource = { "let x" }
        #expect(await editor.highlights(for: "a.txt") == [SyntaxSpan(range: 0..<5, kind: .keyword)])
        let plain = session()
        await plain.open("a.txt")
        #expect(await plain.highlights(for: "a.txt") == nil)
    }

    @Test func deletionClosesCleanTabAndMarksDirtyOne() async {
        await files.set("a.txt", "a")
        await files.set("b.txt", "b")
        let editor = session()
        await editor.open("a.txt")
        await editor.open("b.txt")
        editor.markEdited("b.txt")
        editor.fileDeletedOnDisk("a.txt")
        editor.fileDeletedOnDisk("b.txt")
        #expect(editor.documents.map(\.path) == ["b.txt"])
        #expect(editor.document(for: "b.txt")?.isDeletedOnDisk == true)
    }

    // MARK: - Preview-вкладка диффа коммита

    @Test func commitDiffOpensOneReusablePreviewTabAfterFiles() async {
        await files.set("a.txt", "a")
        let editor = session()
        await editor.open("a.txt")
        editor.showCommitDiff(ObjectID("1111111111aa"), "src/x.swift")
        #expect(editor.tabs == [.file("a.txt"), .commitDiff])
        #expect(editor.selectedTab == .commitDiff)
        #expect(editor.selectedPath == nil && editor.selected == nil, "выбран дифф, а не файл")
        #expect(editor.commitDiff?.title == "x.swift @ 11111111")
        #expect(editor.commitDiff?.toolTip == "src/x.swift\n1111111111aa")

        // Другой файл или коммит заменяет содержимое той же вкладки.
        editor.showCommitDiff(ObjectID("2222222222bb"), "b.txt")
        #expect(editor.tabs == [.file("a.txt"), .commitDiff])
        #expect(editor.commitDiff == CommitDiffTab(commit: ObjectID("2222222222bb"), path: "b.txt"))
    }

    @Test func selectedFilePathCoversFileAndCommitDiffTabs() async {
        await files.set("a.txt", "a")
        let editor = session()
        #expect(editor.selectedFilePath == nil, "вкладок нет")
        await editor.open("a.txt")
        #expect(editor.selectedFilePath == "a.txt")
        editor.showCommitDiff(ObjectID("1111111111aa"), "src/x.swift")
        #expect(editor.selectedFilePath == "src/x.swift")
        editor.closeCommitDiff()
        #expect(editor.selectedFilePath == "a.txt")
    }

    @Test func sameCommitDiffOnlyActivatesTab() async {
        await files.set("a.txt", "a")
        let editor = session()
        editor.showCommitDiff(ObjectID("abc"), "b.txt")
        await editor.open("a.txt")
        #expect(editor.selectedTab == .file("a.txt"))
        editor.showCommitDiff(ObjectID("abc"), "b.txt")
        #expect(editor.selectedTab == .commitDiff)
        #expect(editor.tabs.count == 2)
        editor.select(.file("a.txt"))
        #expect(editor.selectedPath == "a.txt")
        editor.select(.commitDiff)
        #expect(editor.selectedTab == .commitDiff)
    }

    @Test func closingCommitDiffSelectsNeighbourAndNextSelectionReopensIt() async {
        await files.set("a.txt", "a")
        await files.set("b.txt", "b")
        let editor = session()
        await editor.open("a.txt")
        await editor.open("b.txt")
        editor.showCommitDiff(ObjectID("abc"), "c.txt")
        editor.closeCommitDiff()
        #expect(editor.commitDiff == nil)
        #expect(editor.tabs == [.file("a.txt"), .file("b.txt")])
        #expect(editor.selectedTab == .file("b.txt"), "соседняя вкладка слева")

        editor.select(.commitDiff)
        #expect(editor.selectedTab == .file("b.txt"), "закрытую вкладку не выбрать")
        editor.showCommitDiff(ObjectID("abc"), "c.txt")
        #expect(editor.selectedTab == .commitDiff, "следующий выбор открывает вкладку снова")
    }

    @Test func closingFileNextToCommitDiffSelectsIt() async {
        await files.set("a.txt", "a")
        let editor = session()
        editor.showCommitDiff(ObjectID("abc"), "c.txt")
        await editor.open("a.txt")
        editor.close("a.txt")
        #expect(editor.selectedTab == .commitDiff, "соседняя вкладка справа — дифф")
        editor.closeCommitDiff()
        #expect(editor.selectedTab == nil && editor.tabs.isEmpty)
    }

    @Test func closingUnselectedCommitDiffKeepsSelection() async {
        await files.set("a.txt", "a")
        let editor = session()
        editor.showCommitDiff(ObjectID("abc"), "c.txt")
        await editor.open("a.txt")
        editor.closeCommitDiff()
        #expect(editor.selectedTab == .file("a.txt"))
        #expect(!editor.hasUnsavedChanges)
    }
}
