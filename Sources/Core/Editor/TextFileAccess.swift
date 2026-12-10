/// Чтение и запись файлов рабочего дерева для редактора. Реализация — адаптер файловой
/// системы, подключается в Main; пути — относительно корня репозитория.
///
/// Методы вызываются с любого актора и выполняются вне главного потока.
public protocol TextFileAccess: Sendable {
    /// Байты файла. Если файл больше `maxBytes`, содержимое не читается: `.tooLarge(size)`.
    func read(_ path: RepoPath, maxBytes: Int) async throws(EditorFileError) -> FileReadResult
    /// Записать байты целиком (атомарно: временный файл и замена).
    func write(_ bytes: [UInt8], to path: RepoPath) async throws(EditorFileError)
}

public enum FileReadResult: Equatable, Sendable {
    case content([UInt8])
    case tooLarge(size: Int)
}

/// Ошибка чтения или записи файла, с текстом для человека.
public struct EditorFileError: Error, Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case notFound
        case permissionDenied
        case isDirectory
        case other
    }

    public let kind: Kind
    public let message: String

    public init(kind: Kind, message: String) {
        self.kind = kind
        self.message = message
    }
}
