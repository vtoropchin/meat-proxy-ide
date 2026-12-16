import Core
import Testing

/// Файловая система в памяти: пути → вид; журнал операций.
private actor FakeFileSystem: FileOperating {
    var items: [String: FileItemKind]
    var log: [String] = []
    var failing: Set<String> = []
    /// Каталоги-ссылки: путь ссылки → настоящий путь.
    var links: [String: String] = [:]
    /// Вызывается посреди перемещения и удаления (проверка заморозки вкладок).
    var duringMutation: (@Sendable () async -> Void)?

    init(_ items: [String: FileItemKind]) { self.items = items }

    func setLink(_ path: String, to target: String) { links[path] = target }
    func fail(_ path: String) { failing.insert(path) }
    func onMutation(_ body: @escaping @Sendable () async -> Void) { duringMutation = body }

    func kind(atPath path: String) async -> FileItemKind? { items[path] }

    func canonicalPath(ofDirectory path: String) async -> String? {
        for (link, target) in links where path == link || path.hasPrefix(link + "/") {
            return target + path.dropFirst(link.count)
        }
        return items[path] == .directory ? path : nil
    }

    func copyItem(atPath source: String, toPath destination: String) async throws(FileOperationError) {
        if failing.contains(source) { throw FileOperationError(message: "copy failed: \(source)") }
        guard items[destination] == nil else { throw FileOperationError(message: "exists: \(destination)") }
        log.append("copy \(source) -> \(destination)")
        for (path, kind) in items where path == source || path.hasPrefix(source + "/") {
            items[destination + path.dropFirst(source.count)] = kind
        }
    }

    func moveItem(atPath source: String, toPath destination: String) async throws(FileOperationError) {
        if failing.contains(source) { throw FileOperationError(message: "move failed: \(source)") }
        await duringMutation?()
        log.append("move \(source) -> \(destination)")
        for (path, kind) in items where path == source || path.hasPrefix(source + "/") {
            items[path] = nil
            items[destination + path.dropFirst(source.count)] = kind
        }
    }

    func trashItem(atPath path: String) async throws(FileOperationError) {
        if failing.contains(path) { throw FileOperationError(message: "trash failed: \(path)") }
        await duringMutation?()
        log.append("trash \(path)")
        for key in items.keys where key == path || key.hasPrefix(path + "/") { items[key] = nil }
    }

    func isSameItem(atPath first: String, andPath second: String) async -> Bool {
        first.lowercased() == second.lowercased()
    }
}

/// Диалоги: ответы заданы заранее, вопросы записываются.
@MainActor
private final class ScriptedPrompts: FileOperationPrompting {
    var names: [String?] = []
    var directories: [String?] = []
    var copies: [CopyRequest?] = []
    var confirms = true
    private(set) var nameQuestions: [NamePrompt] = []
    private(set) var directoryQuestions: [DirectoryPrompt] = []
    private(set) var copyQuestions: [CopyPrompt] = []
    private(set) var deletions: [DeletePrompt] = []
    private(set) var errors: [String] = []

    func askName(_ prompt: NamePrompt) async -> String? {
        nameQuestions.append(prompt)
        return names.isEmpty ? nil : names.removeFirst()
    }

    func askDirectory(_ prompt: DirectoryPrompt) async -> String? {
        directoryQuestions.append(prompt)
        return directories.isEmpty ? nil : directories.removeFirst()
    }

    func askCopy(_ prompt: CopyPrompt) async -> CopyRequest? {
        copyQuestions.append(prompt)
        return copies.isEmpty ? nil : copies.removeFirst()
    }

    func confirmDelete(_ prompt: DeletePrompt) async -> Bool {
        deletions.append(prompt)
        return confirms
    }

    func showError(_ message: String) async {
        errors.append(message)
    }
}

private actor TabFiles: TextFileAccess {
    var files: [RepoPath: [UInt8]] = [:]
    var writes: [RepoPath] = []

    func set(_ path: RepoPath, _ text: String) { files[path] = Array(text.utf8) }

    func read(_ path: RepoPath, maxBytes: Int) async throws(EditorFileError) -> FileReadResult {
        guard let bytes = files[path] else { throw EditorFileError(kind: .notFound, message: "нет файла") }
        return .content(bytes)
    }

    func write(_ bytes: [UInt8], to path: RepoPath) async throws(EditorFileError) {
        files[path] = bytes
        writes.append(path)
    }
}

@MainActor
@Suite struct ProjectFileOperationsTests {
    private let disk = FakeFileSystem([
        "/r": .directory,
        "/r/a.txt": .file,
        "/r/b.txt": .file,
        "/r/src": .directory,
        "/r/src/main.swift": .file,
        "/r/src/deep": .directory,
        "/r/src/deep/x.swift": .file,
        "/r/lib": .directory,
        "/r/lib/a.txt": .file,
        "/r/link.txt": .symbolicLink,
        "/out": .directory,
        "/out/ext.txt": .file,
        "/out/a.txt": .file,
    ])
    private let prompts = ScriptedPrompts()
    private let tabs = TabFiles()
    private let editor: EditorSession
    private let operations: ProjectFileOperations

    init() {
        let editor = EditorSession(files: tabs, baseline: nil)
        self.editor = editor
        operations = ProjectFileOperations(
            root: RepositoryRoot(path: "/r"), files: disk, editor: editor, prompts: prompts)
    }

    private var log: [String] { get async { await disk.log } }

    private func open(_ path: RepoPath, dirty text: String? = nil) async {
        await tabs.set(path, "disk")
        await editor.open(path)
        if let text {
            editor.document(for: path)?.textSource = { text }
            editor.markEdited(path)
        }
    }

    // MARK: Rename (⇧F6)

    @Test func renameMovesWithinTheDirectory() async {
        prompts.names = ["c.txt"]
        let result = await operations.rename("src/main.swift")
        #expect(await log == ["move /r/src/main.swift -> /r/src/c.txt"])
        #expect(result == ["src/c.txt"])
        #expect(prompts.nameQuestions.first?.initial == "main.swift")
    }

    @Test func renameToAnExistingNameIsAValidationErrorInTheDialog() async {
        prompts.names = ["b.txt", "free.txt"]
        await operations.rename("a.txt")
        #expect(prompts.nameQuestions.count == 2)
        #expect(prompts.nameQuestions.last?.error?.contains("b.txt") == true)
        #expect(prompts.nameQuestions.last?.initial == "b.txt")
        #expect(await log == ["move /r/a.txt -> /r/free.txt"])
    }

    @Test func renameRejectsInvalidNames() async {
        prompts.names = ["x/y", "..", nil]
        await operations.rename("a.txt")
        #expect(prompts.nameQuestions.count == 3)
        #expect(prompts.nameQuestions[1].error != nil)
        #expect(prompts.nameQuestions[2].error != nil)
        #expect(await log.isEmpty)
    }

    @Test func renameToTheSameNameDoesNothing() async {
        prompts.names = ["a.txt"]
        let result = await operations.rename("a.txt")
        #expect(result.isEmpty)
        #expect(await log.isEmpty)
    }

    @Test func caseOnlyRenameIsAllowed() async {
        let disk = FakeFileSystem(["/r": .directory, "/r/a.txt": .file, "/r/A.txt": .file])
        let operations = ProjectFileOperations(
            root: RepositoryRoot(path: "/r"), files: disk, editor: editor, prompts: prompts)
        prompts.names = ["A.txt"]
        await operations.rename("a.txt")
        #expect(await disk.log == ["move /r/a.txt -> /r/A.txt"])
    }

    @Test func theProjectRootCannotBeRenamed() async {
        prompts.names = ["other"]
        await operations.rename("")
        #expect(prompts.nameQuestions.isEmpty)
        #expect(prompts.errors.count == 1)
        #expect(await log.isEmpty)
    }

    @Test func itemsBehindALinkLeadingOutsideAreNotTouched() async {
        await disk.setLink("/r/escape", to: "/out")
        prompts.names = ["renamed.txt"]
        await operations.rename("escape/ext.txt")
        await operations.delete(["escape/ext.txt"])
        #expect(await log.isEmpty)
        #expect(prompts.errors.count == 2)
    }

    @Test func aFailedMoveIsReported() async {
        await disk.fail("/r/a.txt")
        prompts.names = ["c.txt"]
        let result = await operations.rename("a.txt")
        #expect(result.isEmpty)
        #expect(prompts.errors == ["move failed: /r/a.txt"])
    }

    // MARK: Move (F6)

    @Test func moveToAnotherDirectory() async {
        prompts.directories = ["lib"]
        let result = await operations.move(["b.txt", "src"])
        #expect(await log == ["move /r/b.txt -> /r/lib/b.txt", "move /r/src -> /r/lib/src"])
        #expect(result == ["lib/b.txt", "lib/src"])
    }

    @Test func moveDialogStartsAtTheParentDirectory() async {
        prompts.directories = [nil]
        await operations.move(["src/main.swift"])
        #expect(prompts.directoryQuestions.first?.initial == "src")
    }

    @Test func moveToAnExistingNameIsAValidationError() async {
        prompts.directories = ["lib", nil]
        await operations.move(["a.txt"])
        #expect(prompts.directoryQuestions.count == 2)
        #expect(prompts.directoryQuestions.last?.error?.contains("a.txt") == true)
        #expect(await log.isEmpty)
    }

    @Test func nothingMovesWhenOneOfTheItemsConflicts() async {
        prompts.directories = ["lib", nil]
        await operations.move(["b.txt", "a.txt"])
        #expect(await log.isEmpty)
    }

    @Test(arguments: ["src", "src/deep"])
    func aDirectoryCannotMoveIntoItself(_ target: String) async {
        prompts.directories = [target, nil]
        await operations.move(["src"])
        #expect(prompts.directoryQuestions.count == 2)
        #expect(prompts.directoryQuestions.last?.error != nil)
        #expect(await log.isEmpty)
    }

    @Test func aDirectoryCannotMoveIntoItselfThroughALink() async {
        await disk.setLink("/r/alias", to: "/r/src/deep")
        prompts.directories = ["alias", nil]
        await operations.move(["src"])
        #expect(prompts.directoryQuestions.last?.error != nil)
        #expect(await log.isEmpty)
    }

    @Test(arguments: ["..", "/out", "missing", "escape"])
    func moveTargetMustBeAnExistingDirectoryInsideTheProject(_ target: String) async {
        await disk.setLink("/r/escape", to: "/out")
        prompts.directories = [target, nil]
        await operations.move(["a.txt"])
        #expect(prompts.directoryQuestions.count == 2)
        #expect(prompts.directoryQuestions.last?.error != nil)
        #expect(await log.isEmpty)
    }

    @Test func moveToTheSameDirectoryDoesNothing() async {
        prompts.directories = [""]
        let result = await operations.move(["a.txt"])
        #expect(result.isEmpty)
        #expect(await log.isEmpty)
    }

    @Test func twoMovedItemsWithOneNameConflict() async {
        prompts.directories = ["src/deep", nil]
        await operations.move(["a.txt", "lib/a.txt"])
        #expect(prompts.directoryQuestions.last?.error != nil)
        #expect(await log.isEmpty)
    }

    // MARK: Copy… (F5)

    @Test func copyDialogSuggestsAFreeName() async {
        prompts.copies = [nil]
        await operations.copy(["a.txt"])
        #expect(prompts.copyQuestions.first?.name == "a copy.txt")
        #expect(prompts.copyQuestions.first?.directory == "")
    }

    @Test func copyWithNameAndDirectory() async {
        prompts.copies = [CopyRequest(name: "z.txt", directory: "src")]
        let result = await operations.copy(["a.txt"])
        #expect(await log == ["copy /r/a.txt -> /r/src/z.txt"])
        #expect(result == ["src/z.txt"])
    }

    @Test func copyOntoAnExistingNameAsksAgainWithAFreeName() async {
        prompts.copies = [CopyRequest(name: "a.txt", directory: "lib"), nil]
        await operations.copy(["b.txt"])
        #expect(prompts.copyQuestions.count == 2)
        #expect(prompts.copyQuestions.last?.name == "a copy.txt")
        #expect(prompts.copyQuestions.last?.directory == "lib")
        #expect(prompts.copyQuestions.last?.error != nil)
        #expect(await log.isEmpty)
    }

    @Test func copyRejectsAnInvalidName() async {
        prompts.copies = [CopyRequest(name: "x/y", directory: ""), nil]
        await operations.copy(["a.txt"])
        #expect(prompts.copyQuestions.last?.error != nil)
        #expect(await log.isEmpty)
    }

    @Test func aDirectoryCannotBeCopiedIntoItself() async {
        prompts.copies = [CopyRequest(name: "src", directory: "src/deep"), nil]
        await operations.copy(["src"])
        #expect(prompts.copyQuestions.last?.error != nil)
        #expect(await log.isEmpty)
    }

    @Test func copyOfSeveralItemsAsksForTheDirectoryAndThenForConflictingNames() async {
        prompts.directories = ["lib"]
        prompts.names = ["a2.txt"]
        let result = await operations.copy(["b.txt", "a.txt"])
        #expect(prompts.nameQuestions.map(\.initial) == ["a copy.txt"])
        #expect(await log == ["copy /r/b.txt -> /r/lib/b.txt", "copy /r/a.txt -> /r/lib/a2.txt"])
        #expect(result == ["lib/b.txt", "lib/a2.txt"])
    }

    // MARK: Paste (⌘V)

    @Test func pasteIntoAnotherDirectoryCopies() async {
        let result = await operations.paste(["/r/b.txt"], cut: false, into: "lib")
        #expect(await log == ["copy /r/b.txt -> /r/lib/b.txt"])
        #expect(result == ["lib/b.txt"])
        #expect(prompts.nameQuestions.isEmpty)
    }

    @Test func pasteIntoTheSameDirectoryAsksWithAFinderName() async {
        prompts.names = ["a copy.txt"]
        await operations.paste(["/r/a.txt"], cut: false, into: "")
        #expect(prompts.nameQuestions.map(\.initial) == ["a copy.txt"])
        #expect(await log == ["copy /r/a.txt -> /r/a copy.txt"])
    }

    @Test func theSuggestedNameSkipsTakenNames() async {
        let disk = FakeFileSystem(["/r": .directory, "/r/a.txt": .file, "/r/a copy.txt": .file])
        let operations = ProjectFileOperations(
            root: RepositoryRoot(path: "/r"), files: disk, editor: editor, prompts: prompts)
        prompts.names = [nil]
        await operations.paste(["/r/a.txt"], cut: false, into: "")
        #expect(prompts.nameQuestions.map(\.initial) == ["a copy 2.txt"])
    }

    @Test func aTakenNameTypedInTheDialogIsRejected() async {
        prompts.names = ["b.txt", "ok.txt"]
        await operations.paste(["/r/a.txt"], cut: false, into: "")
        #expect(prompts.nameQuestions.count == 2)
        #expect(prompts.nameQuestions.last?.error != nil)
        #expect(await log == ["copy /r/a.txt -> /r/ok.txt"])
    }

    @Test func cancellingTheNameDialogStopsThePaste() async {
        prompts.names = [nil]
        let result = await operations.paste(["/r/a.txt", "/out/ext.txt"], cut: false, into: "")
        #expect(result.isEmpty)
        #expect(await log.isEmpty)
    }

    @Test func externalFilesAreCopiedIntoTheProject() async {
        let result = await operations.paste(["/out/ext.txt"], cut: false, into: "src")
        #expect(await log == ["copy /out/ext.txt -> /r/src/ext.txt"])
        #expect(result == ["src/ext.txt"])
    }

    @Test func externalFilesCannotBeMovedIn() async {
        await operations.paste(["/out/ext.txt"], cut: true, into: "src")
        #expect(await log.isEmpty)
        #expect(prompts.errors.count == 1)
    }

    @Test func nothingIsPastedOutsideTheProject() async {
        await disk.setLink("/r/escape", to: "/out")
        await operations.paste(["/r/b.txt"], cut: false, into: "escape")
        #expect(await log.isEmpty)
        #expect(prompts.errors.count == 1)
    }

    @Test func cutAndPasteMoves() async {
        let result = await operations.paste(["/r/b.txt"], cut: true, into: "src")
        #expect(await log == ["move /r/b.txt -> /r/src/b.txt"])
        #expect(result == ["src/b.txt"])
    }

    @Test func cutAndPasteIntoTheSameDirectoryDoesNothing() async {
        let result = await operations.paste(["/r/b.txt"], cut: true, into: "")
        #expect(result.isEmpty)
        #expect(prompts.nameQuestions.isEmpty)
        #expect(await log.isEmpty)
    }

    @Test func cutAndPasteOntoATakenNameAsksForANewName() async {
        prompts.names = ["moved.txt"]
        await operations.paste(["/r/a.txt"], cut: true, into: "lib")
        #expect(await log == ["move /r/a.txt -> /r/lib/moved.txt"])
    }

    @Test func pasteOfADirectoryIntoItsDescendantIsRefused() async {
        await operations.paste(["/r/src"], cut: false, into: "src/deep")
        #expect(await log.isEmpty)
        #expect(prompts.errors.count == 1)
    }

    @Test func pasteOfTheProjectRootIsRefused() async {
        await operations.paste(["/r"], cut: true, into: "src")
        #expect(await log.isEmpty)
        #expect(prompts.errors.count == 1)
    }

    @Test func nestedSourcesArePastedOnce() async {
        await operations.paste(["/r/src", "/r/src/main.swift"], cut: false, into: "lib")
        #expect(await log == ["copy /r/src -> /r/lib/src"])
    }

    @Test func aMissingSourceIsReportedAndTheRestIsPasted() async {
        let result = await operations.paste(["/r/gone.txt", "/r/b.txt"], cut: false, into: "lib")
        #expect(result == ["lib/b.txt"])
        #expect(prompts.errors.count == 1)
    }

    @Test func aSymbolicLinkIsMovedAsALink() async {
        await operations.paste(["/r/link.txt"], cut: true, into: "lib")
        #expect(await log == ["move /r/link.txt -> /r/lib/link.txt"])
    }

    // MARK: Delete (⌫)

    @Test func deleteTrashesAfterConfirmation() async {
        let deleted = await operations.delete(["a.txt", "src", "src/main.swift"])
        #expect(deleted == ["a.txt", "src"])
        #expect(await log == ["trash /r/a.txt", "trash /r/src"])
        #expect(prompts.deletions.first?.names == ["a.txt", "src"])
    }

    @Test func refusedConfirmationDeletesNothing() async {
        prompts.confirms = false
        let deleted = await operations.delete(["a.txt"])
        #expect(deleted.isEmpty)
        #expect(await log.isEmpty)
    }

    @Test func theProjectRootCannotBeDeleted() async {
        await operations.delete([""])
        #expect(prompts.deletions.isEmpty)
        #expect(prompts.errors.count == 1)
        #expect(await log.isEmpty)
    }

    @Test func confirmationMentionsUnsavedFiles() async {
        await open("src/main.swift", dirty: "edited")
        await open("b.txt")
        await operations.delete(["src", "b.txt"])
        #expect(prompts.deletions.first?.unsaved == ["src/main.swift"])
    }

    @Test func confirmationListsAtMostFiveNames() {
        let prompt = DeletePrompt(names: (1...7).map { "f\($0)" }, unsaved: [])
        #expect(prompt.title == "Delete 7 items?")
        #expect(prompt.details.contains("f5"))
        #expect(!prompt.details.contains("f6"))
        #expect(prompt.details.contains("2 more"))
    }

    @Test func confirmationForOneItemNamesIt() {
        let prompt = DeletePrompt(names: ["a.txt"], unsaved: ["a.txt"])
        #expect(prompt.title == "Delete “a.txt”?")
        #expect(prompt.details.contains("Unsaved changes"))
    }

    // MARK: Вкладки (D7)

    @Test func renamingAFileMovesItsTabWithUnsavedText() async {
        await open("src/main.swift", dirty: "edited")
        prompts.names = ["app.swift"]
        await operations.rename("src/main.swift")
        #expect(editor.document(for: "src/main.swift") == nil)
        let document = editor.document(for: "src/app.swift")
        #expect(document?.hasUnsavedChanges == true)
        #expect(document?.loadedText == "edited")
        #expect(editor.selectedPath == "src/app.swift")
    }

    @Test func movingADirectoryMovesTheTabsInside() async {
        await open("src/main.swift")
        await open("src/deep/x.swift")
        await open("b.txt")
        prompts.directories = ["lib"]
        await operations.move(["src"])
        #expect(editor.documents.map(\.path) == ["lib/src/main.swift", "lib/src/deep/x.swift", "b.txt"])
    }

    @Test func deletingClosesTheTabsInsideDiscardingEdits() async {
        await open("src/main.swift", dirty: "edited")
        await open("b.txt")
        await operations.delete(["src"])
        #expect(editor.documents.map(\.path) == ["b.txt"])
        #expect(await tabs.writes.isEmpty)
    }

    @Test func aFailedTrashKeepsTheTabs() async {
        await open("b.txt", dirty: "edited")
        await disk.fail("/r/b.txt")
        await operations.delete(["b.txt"])
        #expect(editor.document(for: "b.txt")?.hasUnsavedChanges == true)
        #expect(prompts.errors.count == 1)
    }

    @Test func aFailedMoveKeepsTheTabs() async {
        await open("b.txt", dirty: "edited")
        await disk.fail("/r/b.txt")
        prompts.directories = ["lib"]
        await operations.move(["b.txt"])
        #expect(editor.document(for: "b.txt")?.hasUnsavedChanges == true)
    }

    @Test func renameOntoThePathOfAnOpenTabIsRefused() async {
        // Файла c.txt на диске уже нет (удалён извне), но его вкладка с правками открыта.
        await open("c.txt", dirty: "mine")
        await open("b.txt")
        prompts.names = ["c.txt"]
        let result = await operations.rename("b.txt")
        #expect(result.isEmpty)
        #expect(await log.isEmpty)
        #expect(prompts.errors.count == 1)
        #expect(editor.documents.map(\.path) == ["c.txt", "b.txt"])
    }

    @Test func movingATabDeletedOnDiskIsRefused() async {
        await open("src/main.swift", dirty: "mine")
        editor.fileDeletedOnDisk("src/main.swift")
        prompts.directories = ["lib"]
        let result = await operations.move(["src"])
        #expect(result.isEmpty)
        #expect(await log.isEmpty)
        #expect(prompts.errors.count == 1)
        #expect(editor.document(for: "src/main.swift")?.isDeletedOnDisk == true)
    }

    @Test func nothingIsSavedToTheOldPathWhileTheMoveRuns() async {
        await open("b.txt", dirty: "edited")
        let editor = editor
        await disk.onMutation { @MainActor in
            let saved = await editor.save("b.txt")
            #expect(!saved)
        }
        prompts.directories = ["lib"]
        await operations.move(["b.txt"])
        #expect(await tabs.writes.isEmpty)
        #expect(await editor.save("lib/b.txt"))
        #expect(await tabs.writes == ["lib/b.txt"])
    }

    @Test func aDiskDeletionReportedWhileTheMoveRunsDoesNotCloseTheTab() async {
        await open("b.txt")
        let editor = editor
        await disk.onMutation { @MainActor in editor.fileDeletedOnDisk("b.txt") }
        prompts.directories = ["lib"]
        await operations.move(["b.txt"])
        #expect(editor.document(for: "lib/b.txt") != nil)
    }
}
