import Core
import Testing

/// Файлы в памяти для редактора и монитора: одна «файловая система».
private actor Disk: TextFileAccess, FileContentReading {
    var files: [RepoPath: [UInt8]] = [:]
    /// Задержка записи: правки во время сохранения.
    var writeGate: CheckedContinuation<Void, Never>?
    var holdWrites = false

    func set(_ path: RepoPath, _ text: String?) { files[path] = text.map { Array($0.utf8) } }
    func text(_ path: RepoPath) -> String? { files[path].map { String(decoding: $0, as: UTF8.self) } }
    func setHoldWrites(_ value: Bool) { holdWrites = value }
    func releaseWrite() { writeGate?.resume(); writeGate = nil }
    var isWriteHeld: Bool { writeGate != nil }

    func read(_ path: RepoPath, maxBytes: Int) async throws(EditorFileError) -> FileReadResult {
        guard let bytes = files[path] else { throw EditorFileError(kind: .notFound, message: "нет файла") }
        return .content(bytes)
    }

    func write(_ bytes: [UInt8], to path: RepoPath) async throws(EditorFileError) {
        if holdWrites { await withCheckedContinuation { writeGate = $0 } }
        files[path] = bytes
    }

    nonisolated func contents(atPath path: String) async throws -> [UInt8]? {
        await files[RepoPath(String(path.dropFirst("/repo/".count)))]
    }
}

@MainActor
@Suite struct EditorDiskSyncTests {
    private let disk = Disk()

    private func setUp() -> (EditorSession, OpenFilesMonitor) {
        let monitor = OpenFilesMonitor(root: RepositoryRoot(path: "/repo"), reader: disk)
        let editor = EditorSession(files: disk, baseline: nil)
        editor.connect(to: monitor)
        return (editor, monitor)
    }

    /// Внешняя правка: монитор сверяет файл и отдаёт указание; редактор его применяет.
    private func externalChange(
        _ path: RepoPath, _ text: String?, editor: EditorSession, monitor: OpenFilesMonitor
    ) async {
        await disk.set(path, text)
        var updates = monitor.updates().makeAsyncIterator()
        await monitor.process(changed: [path], rescanAll: false)
        guard monitor.conflicts.isEmpty else { return }
        if let update = await updates.next() { await editor.apply(update) }
    }

    @Test func openEditSaveCloseReachTheMonitor() async throws {
        await disk.set("a.txt", "v1")
        let (editor, monitor) = setUp()
        await editor.open("a.txt")
        #expect(monitor.trackedPaths == ["a.txt"])

        let document = try #require(editor.selected)
        document.textSource = { "mine" }
        editor.markEdited("a.txt")
        // Правки известны монитору: внешнее изменение — конфликт, а не перезагрузка.
        await disk.set("a.txt", "theirs")
        await monitor.process(changed: ["a.txt"], rescanAll: false)
        #expect(monitor.conflicts == [OpenFileConflict(path: "a.txt", kind: .modified)])

        // Сохранение снимает конфликт; своя запись не считается внешним изменением.
        #expect(await editor.save("a.txt"))
        #expect(monitor.conflicts.isEmpty)
        await monitor.process(changed: ["a.txt"], rescanAll: false)
        #expect(monitor.conflicts.isEmpty)

        editor.close("a.txt")
        #expect(monitor.trackedPaths.isEmpty)
    }

    @Test func cleanFileReloadsAndDeletedCleanFileCloses() async throws {
        await disk.set("a.txt", "v1")
        let (editor, monitor) = setUp()
        await editor.open("a.txt")
        await externalChange("a.txt", "v2", editor: editor, monitor: monitor)
        #expect(editor.selected?.loadedText == "v2")
        #expect(editor.selected?.contentVersion == 1)

        await externalChange("a.txt", nil, editor: editor, monitor: monitor)
        #expect(editor.documents.isEmpty)
        #expect(monitor.trackedPaths.isEmpty)
    }

    @Test func conflictReloadTakesDiskVersion() async throws {
        await disk.set("a.txt", "v1")
        let (editor, monitor) = setUp()
        await editor.open("a.txt")
        let document = try #require(editor.selected)
        document.textSource = { "mine" }
        editor.markEdited("a.txt")
        await disk.set("a.txt", "theirs")
        await monitor.process(changed: ["a.txt"], rescanAll: false)
        let conflict = try #require(monitor.conflicts.first)

        var updates = monitor.updates().makeAsyncIterator()
        editor.resolveConflict(conflict, .reload, in: monitor)
        let update = try #require(await updates.next())
        document.textSource = nil  // пане перечитает буфер из content
        await editor.apply(update)
        #expect(document.loadedText == "theirs")
        #expect(!document.hasUnsavedChanges)
        #expect(monitor.conflicts.isEmpty)
    }

    @Test func conflictKeepMineKeepsEditsAndOverwritesOnSave() async throws {
        await disk.set("a.txt", "v1")
        let (editor, monitor) = setUp()
        await editor.open("a.txt")
        let document = try #require(editor.selected)
        document.textSource = { "mine" }
        editor.markEdited("a.txt")
        await disk.set("a.txt", "theirs")
        await monitor.process(changed: ["a.txt"], rescanAll: false)
        editor.resolveConflict(try #require(monitor.conflicts.first), .keepMine, in: monitor)
        #expect(monitor.conflicts.isEmpty)
        #expect(document.hasUnsavedChanges)
        #expect(await editor.save("a.txt"))
        #expect(await disk.text("a.txt") == "mine")
    }

    @Test func deletedWithEditsCloseOrKeep() async throws {
        await disk.set("a.txt", "a")
        await disk.set("b.txt", "b")
        let (editor, monitor) = setUp()
        await editor.open("a.txt")
        await editor.open("b.txt")
        for path: RepoPath in ["a.txt", "b.txt"] {
            editor.document(for: path)?.textSource = { "mine" }
            editor.markEdited(path)
            await disk.set(path, nil)
        }
        await monitor.process(changed: ["a.txt", "b.txt"], rescanAll: false)
        #expect(monitor.conflicts.map(\.kind) == [.deleted, .deleted])

        editor.resolveConflict(monitor.conflicts[0], .reload, in: monitor)  // «Закрыть без сохранения»
        editor.resolveConflict(monitor.conflicts[0], .keepMine, in: monitor)
        #expect(editor.documents.map(\.path) == ["b.txt"])
        #expect(editor.document(for: "b.txt")?.isDeletedOnDisk == true)
        #expect(monitor.trackedPaths == ["b.txt"])
        #expect(monitor.conflicts.isEmpty)
    }

    /// Правки, набранные во время записи, остаются известны монитору: внешнее изменение
    /// после сохранения — конфликт, а не перезагрузка поверх них.
    @Test func editsDuringSaveStayUnsavedInMonitor() async throws {
        await disk.set("a.txt", "v1")
        let (editor, monitor) = setUp()
        await editor.open("a.txt")
        let document = try #require(editor.selected)
        final class Buffer { var text = "v2" }
        let buffer = Buffer()
        document.textSource = { buffer.text }
        editor.markEdited("a.txt")
        await disk.setHoldWrites(true)
        let saving = Task { await editor.save("a.txt") }
        while await !disk.isWriteHeld { await Task.yield() }
        buffer.text = "v3"
        await disk.releaseWrite()
        #expect(await saving.value)
        #expect(document.hasUnsavedChanges)

        await disk.setHoldWrites(false)
        await disk.set("a.txt", "theirs")
        await monitor.process(changed: ["a.txt"], rescanAll: false)
        #expect(monitor.conflicts == [OpenFileConflict(path: "a.txt", kind: .modified)])
    }
}
