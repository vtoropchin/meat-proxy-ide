import Core
import Testing

/// Файлы в памяти с журналом записей.
private actor MemoryFiles: TextFileAccess {
    var files: [RepoPath: [UInt8]] = [:]
    var writes: [RepoPath] = []

    func set(_ path: RepoPath, _ text: String) { files[path] = Array(text.utf8) }
    func text(_ path: RepoPath) -> String? { files[path].map { String(decoding: $0, as: UTF8.self) } }

    func read(_ path: RepoPath, maxBytes: Int) async throws(EditorFileError) -> FileReadResult {
        guard let bytes = files[path] else { throw EditorFileError(kind: .notFound, message: "нет файла") }
        return .content(bytes)
    }

    func write(_ bytes: [UInt8], to path: RepoPath) async throws(EditorFileError) {
        files[path] = bytes
        writes.append(path)
    }
}

/// Пауза в наборе под управлением теста: ожидание длится, пока тест не отпустит его;
/// отменённое ожидание бросает ошибку, как `Task.sleep`.
private actor IdleGate {
    private var released = false
    func release() { released = true }

    func wait() async throws {
        while !released { try await Task.sleep(for: .milliseconds(1)) }
    }
}

@MainActor
private final class SaveLog: OpenDocumentsObserver {
    var saved: [String] = []
    func editorDidOpen(_ path: RepoPath, diskContent: [UInt8]?) {}
    func editorDidClose(_ path: RepoPath) {}
    func editorDidChangeUnsavedState(_ path: RepoPath, hasUnsavedChanges: Bool) {}
    func editorDidMove(from source: RepoPath, to destination: RepoPath) {}
    func editorDidSave(_ path: RepoPath, content: [UInt8]) {
        saved.append("\(path) \(String(decoding: content, as: UTF8.self))")
    }
}

@MainActor
@Suite struct EditorAutosaveTests {
    private let files = MemoryFiles()
    private let gate = IdleGate()
    private let log = SaveLog()

    /// Сессия с открытыми файлами; правка `edit(_:_:)` меняет буфер и сообщает сессии.
    private func session(_ paths: [RepoPath]) async -> EditorSession {
        for path in paths { await files.set(path, "disk") }
        let editor = EditorSession(files: files, baseline: nil, observer: log)
        for path in paths { await editor.open(path) }
        return editor
    }

    private func edit(_ editor: EditorSession, _ path: RepoPath, _ text: String) {
        editor.document(for: path)?.textSource = { text }
        editor.markEdited(path)
    }

    private func autosave(
        _ editor: EditorSession, isBlocked: @escaping @MainActor (RepoPath) -> Bool = { _ in false },
        isPaused: @escaping @MainActor () -> Bool = { false }, didSave: @escaping @MainActor () async -> Void = {}
    ) -> EditorAutosave {
        let gate = gate
        let autosave = EditorAutosave(
            session: editor, isBlocked: isBlocked, isPaused: isPaused, didSave: didSave,
            sleep: { _ in try await gate.wait() })
        editor.autosave = autosave
        return autosave
    }

    private func waitUntil(_ condition: () async -> Bool) async {
        for _ in 0..<2000 where !(await condition()) { try? await Task.sleep(for: .milliseconds(1)) }
    }

    @Test func pauseInTypingSavesLikeCommandS() async {
        let editor = await session(["a.txt", "b.txt"])
        var refreshed = 0
        let autosave = autosave(editor, didSave: { refreshed += 1 })
        edit(editor, "a.txt", "mine")
        #expect(autosave.isScheduled)
        #expect(await files.writes.isEmpty)

        await gate.release()
        await waitUntil { await !files.writes.isEmpty && !autosave.isScheduled }
        #expect(await files.writes == ["a.txt"])
        #expect(await files.text("a.txt") == "mine")
        // Отпечаток записи — монитору открытых файлов, как при ⌘S.
        #expect(log.saved == ["a.txt mine"])
        #expect(!editor.hasUnsavedChanges)
        #expect(refreshed == 1)
    }

    @Test func everyEditRestartsThePauseAndOneSaveFollows() async {
        let editor = await session(["a.txt"])
        let autosave = autosave(editor)
        edit(editor, "a.txt", "m")
        edit(editor, "a.txt", "mi")
        edit(editor, "a.txt", "mine")
        await gate.release()
        await waitUntil { !autosave.isScheduled }
        try? await Task.sleep(for: .milliseconds(20))
        #expect(await files.writes == ["a.txt"])
        #expect(await files.text("a.txt") == "mine")
    }

    @Test func focusLossSavesAtOnceAndDropsThePendingSave() async {
        let editor = await session(["a.txt"])
        let autosave = autosave(editor)
        edit(editor, "a.txt", "mine")
        await autosave.saveNow()
        #expect(!autosave.isScheduled)
        #expect(await files.writes == ["a.txt"])

        await gate.release()
        try? await Task.sleep(for: .milliseconds(20))
        #expect(await files.writes == ["a.txt"])
    }

    @Test func cancelledPauseDoesNotSave() async {
        let editor = await session(["a.txt"])
        let autosave = autosave(editor)
        edit(editor, "a.txt", "mine")
        autosave.cancel()
        await gate.release()
        try? await Task.sleep(for: .milliseconds(20))
        #expect(await files.writes.isEmpty)
        #expect(editor.hasUnsavedChanges)
    }

    @Test func conflictedAndDeletedFilesWaitForTheUser() async {
        let editor = await session(["a.txt", "b.txt", "c.txt"])
        var refreshed = 0
        let autosave = autosave(editor, isBlocked: { $0 == "b.txt" }, didSave: { refreshed += 1 })
        edit(editor, "a.txt", "A")
        edit(editor, "b.txt", "B")
        edit(editor, "c.txt", "C")
        editor.fileDeletedOnDisk("c.txt")
        #expect(autosave.pendingPaths == ["a.txt"])

        await autosave.saveNow()
        #expect(await files.writes == ["a.txt"])
        #expect(editor.unsavedDocuments.map(\.path) == ["b.txt", "c.txt"])
        #expect(refreshed == 1)

        // Сохранять нечего — состояние репозитория не перечитывается.
        await autosave.saveNow()
        #expect(refreshed == 1)
    }

    @Test func pausedAutosaveWritesNothing() async {
        let editor = await session(["a.txt"])
        final class Pause { var isOn = true }
        let pause = Pause()
        let autosave = autosave(editor, isPaused: { pause.isOn })
        edit(editor, "a.txt", "mine")
        await autosave.saveNow()
        #expect(await files.writes.isEmpty)

        pause.isOn = false
        await autosave.saveNow()
        #expect(await files.writes == ["a.txt"])
    }
}
