/// Наблюдатель открытых файлов — точка подключения сверки с диском (задача FSEvents).
///
/// Методы соответствуют `track`/`untrack`/`setUnsavedChanges`/`didSave` монитора открытых
/// файлов. Обратное направление — `EditorSession.reloadFromDisk` и `fileDeletedOnDisk`.
/// Адаптер хранит сессию слабой ссылкой: сессия держит наблюдателя сильной.
@MainActor
public protocol OpenDocumentsObserver: AnyObject {
    /// Файл открыт; `diskContent` — прочитанные байты (у заглушек «слишком большой» — `nil`).
    func editorDidOpen(_ path: RepoPath, diskContent: [UInt8]?)
    func editorDidClose(_ path: RepoPath)
    func editorDidChangeUnsavedState(_ path: RepoPath, hasUnsavedChanges: Bool)
    func editorDidSave(_ path: RepoPath, content: [UInt8])
    /// Файл открытой вкладки перемещён или переименован приложением.
    func editorDidMove(from source: RepoPath, to destination: RepoPath)
}
