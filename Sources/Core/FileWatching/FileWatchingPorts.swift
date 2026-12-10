// Порты Core для наблюдения за файловой системой. Реализации — модуль FileSystem (FSEvents,
// чтение файлов) и модуль Git (правила .gitignore, каталоги git), подключаются в Main.

/// Событие файловой системы под наблюдаемым корнем.
public struct FileSystemEvent: Hashable, Sendable {
    /// Абсолютный путь, как его сообщила система (симлинки уже разрешены).
    public var path: String
    public var isDirectory: Bool
    /// События потеряны или корень изменился: состояние нужно перечитать целиком,
    /// а не по отдельным путям.
    public var requiresRescan: Bool

    public init(path: String, isDirectory: Bool = false, requiresRescan: Bool = false) {
        self.path = path
        self.isDirectory = isDirectory
        self.requiresRescan = requiresRescan
    }
}

/// Наблюдение за деревом каталогов.
public protocol FileSystemWatching: Sendable {
    /// Пачки событий под `paths` (абсолютными) в порядке поступления. Частые изменения
    /// склеиваются в пачку реализацией (задержка доставки). Завершение потребителя
    /// (отмена задачи, выход из `for await`) останавливает наблюдение.
    func events(under paths: [String]) -> AsyncStream<[FileSystemEvent]>
}

/// Правила игнорирования репозитория (.gitignore, info/exclude, глобальные исключения).
public protocol IgnoreChecking: Sendable {
    /// Подмножество `paths`, которое git игнорирует. Отслеживаемые файлы игнорируемыми не
    /// считаются. Путь каталога передаётся с завершающим `/`.
    func ignoredPaths(_ paths: [RepoPath]) async throws -> Set<RepoPath>
    /// Абсолютные пути служебных каталогов git этого рабочего дерева: свой git-dir и общий
    /// (у связанного worktree они разные и лежат вне рабочего дерева).
    func metadataDirectories() async throws -> [String]
}

/// Чтение содержимого файлов на диске (сверка открытых файлов с внешними изменениями).
public protocol FileContentReading: Sendable {
    /// Байты файла; `nil`, если файла нет.
    func contents(atPath path: String) async throws -> [UInt8]?
}
