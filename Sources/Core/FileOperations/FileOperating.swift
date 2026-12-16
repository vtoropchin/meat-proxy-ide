/// Вид элемента файловой системы, без перехода по символической ссылке.
public enum FileItemKind: Equatable, Sendable {
    case file
    case directory
    /// Символическая ссылка (на файл, каталог или в никуда).
    case symbolicLink
}

/// Ошибка файловой операции с текстом для человека.
public struct FileOperationError: Error, Equatable, Sendable {
    public let message: String

    public init(message: String) {
        self.message = message
    }
}

/// Операции над файлами и каталогами на диске (дерево проекта). Пути абсолютные: источник
/// вставки может лежать вне проекта. Правила «можно ли» — у `ProjectFileOperations`; реализация
/// никогда не перезаписывает существующий элемент и не идёт по символической ссылке — ссылка
/// копируется и перемещается как ссылка.
///
/// Методы вызываются с любого актора и выполняются вне главного потока.
public protocol FileOperating: Sendable {
    /// Вид элемента по самому пути (lstat); `nil` — элемента нет.
    func kind(atPath path: String) async -> FileItemKind?
    /// Настоящий путь существующего каталога: ссылки разрешены, регистр — как на диске;
    /// `nil` — каталога нет.
    func canonicalPath(ofDirectory path: String) async -> String?
    /// Оба пути ведут к одному элементу (регистронезависимый том: `a.txt` и `A.txt`).
    func isSameItem(atPath first: String, andPath second: String) async -> Bool
    func copyItem(atPath source: String, toPath destination: String) async throws(FileOperationError)
    /// Переместить или переименовать, в том числе только регистр имени.
    func moveItem(atPath source: String, toPath destination: String) async throws(FileOperationError)
    /// Переместить в корзину; безвозвратного удаления нет.
    func trashItem(atPath path: String) async throws(FileOperationError)
}
