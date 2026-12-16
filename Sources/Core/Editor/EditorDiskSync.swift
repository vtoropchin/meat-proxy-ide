/// Связка редактора с монитором открытых файлов (`OpenFilesMonitor`, наблюдение FSEvents).
///
/// Прямое направление — `OpenFilesMonitorObserver`: что открыто, закрыто, изменено и
/// записано. Обратное — `followDiskChanges(of:)`: указания монитора `reload`/`deleted`.
/// Конфликты (внешнее изменение при несохранённых правках) показывает баннер, выбор
/// пользователя применяет `resolveConflict(_:_:in:)`.

/// Адаптер `OpenDocumentsObserver` → `OpenFilesMonitor`. Монитор хранится слабо: его
/// держит окно проекта, а сессия держит адаптер.
@MainActor
public final class OpenFilesMonitorObserver: OpenDocumentsObserver {
    public private(set) weak var monitor: OpenFilesMonitor?

    public init(monitor: OpenFilesMonitor) {
        self.monitor = monitor
    }

    public func editorDidOpen(_ path: RepoPath, diskContent: [UInt8]?) {
        monitor?.track(path, diskContent: diskContent)
    }

    public func editorDidClose(_ path: RepoPath) {
        monitor?.untrack(path)
    }

    public func editorDidChangeUnsavedState(_ path: RepoPath, hasUnsavedChanges: Bool) {
        monitor?.setUnsavedChanges(hasUnsavedChanges, for: path)
    }

    public func editorDidSave(_ path: RepoPath, content: [UInt8]) {
        monitor?.didSave(path, content: content)
    }

    public func editorDidMove(from source: RepoPath, to destination: RepoPath) {
        monitor?.retrack(from: source, to: destination)
    }
}

extension EditorSession {
    /// Сообщать монитору об открытых файлах. Вызывать до открытия первой вкладки: уже
    /// открытые вкладки монитор не узнает.
    public func connect(to monitor: OpenFilesMonitor) {
        observer = OpenFilesMonitorObserver(monitor: monitor)
    }

    /// Применять указания монитора, пока задача не отменена (окно закрыто).
    public func followDiskChanges(of monitor: OpenFilesMonitor) async {
        for await update in monitor.updates() {
            await apply(update)
        }
    }

    /// Указание монитора: перечитать буфер с диска или отметить удаление.
    public func apply(_ update: OpenFileUpdate) async {
        switch update {
        case .reload(let path, let bytes): await reloadFromDisk(path, content: bytes)
        case .deleted(let path): fileDeletedOnDisk(path)
        }
    }

    /// Выбор пользователя в баннере конфликта.
    /// - `.reload` изменённого файла — монитор пришлёт `reload` с версией с диска;
    /// - `.reload` удалённого — вкладка закрывается без сохранения;
    /// - `.keepMine` удалённого — вкладка остаётся с пометкой «удалён с диска» (⌘S создаст файл).
    public func resolveConflict(_ conflict: OpenFileConflict, _ resolution: ConflictResolution, in monitor: OpenFilesMonitor) {
        monitor.resolve(conflict.path, resolution)
        switch (conflict.kind, resolution) {
        case (.deleted, .reload): close(conflict.path)
        case (.deleted, .keepMine): fileDeletedOnDisk(conflict.path)
        case (.modified, _): break
        }
    }
}
