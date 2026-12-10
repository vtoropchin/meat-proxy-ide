/// Элемент каталога на диске.
public struct DirectoryEntry: Hashable, Sendable {
    public var name: String
    /// Каталог (симлинк на каталог тоже считается каталогом).
    public var isDirectory: Bool
    /// Символическая ссылка: VCS не заходит за неё (правила игнорирования для её содержимого
    /// не проверяются).
    public var isSymbolicLink: Bool

    public init(name: String, isDirectory: Bool, isSymbolicLink: Bool = false) {
        self.name = name
        self.isDirectory = isDirectory
        self.isSymbolicLink = isSymbolicLink
    }
}

/// Чтение содержимого каталога. Реализация — модуль FileSystem, подключается в Main.
public protocol DirectoryListing: Sendable {
    /// Непосредственные элементы каталога по абсолютному пути (без `.` и `..`, порядок
    /// любой). Чтение — вне главного потока. Каталога нет — пустой список.
    func entries(atPath path: String) async throws -> [DirectoryEntry]
}
