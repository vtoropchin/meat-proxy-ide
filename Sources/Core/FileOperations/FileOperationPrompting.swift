import Foundation

/// Вопрос об имени: переименование или свободное имя при конфликте вставки и копирования.
public struct NamePrompt: Equatable, Sendable {
    public var title: String
    public var initial: String
    /// Почему прошлый ответ не подошёл; `nil` — первый показ без замечаний.
    public var error: String?

    public init(title: String, initial: String, error: String? = nil) {
        self.title = title
        self.initial = initial
        self.error = error
    }
}

/// Вопрос о целевом каталоге (путь от корня проекта).
public struct DirectoryPrompt: Equatable, Sendable {
    public var title: String
    public var initial: String
    public var error: String?

    public init(title: String, initial: String, error: String? = nil) {
        self.title = title
        self.initial = initial
        self.error = error
    }
}

/// Вопрос F5 для одного элемента: имя копии и целевой каталог.
public struct CopyPrompt: Equatable, Sendable {
    public var title: String
    public var name: String
    public var directory: String
    public var error: String?

    public init(title: String, name: String, directory: String, error: String? = nil) {
        self.title = title
        self.name = name
        self.directory = directory
        self.error = error
    }
}

/// Ответ на `CopyPrompt`.
public struct CopyRequest: Equatable, Sendable {
    public var name: String
    public var directory: String

    public init(name: String, directory: String) {
        self.name = name
        self.directory = directory
    }
}

/// Подтверждение удаления в корзину.
public struct DeletePrompt: Equatable, Sendable {
    /// Удаляемые элементы, пути от корня проекта.
    public var names: [String]
    /// Открытые файлы с несохранёнными правками среди удаляемого.
    public var unsaved: [String]

    public static let listLimit = 5

    public init(names: [String], unsaved: [String]) {
        self.names = names
        self.unsaved = unsaved
    }

    public var title: String {
        names.count == 1
            ? String(localized: "Delete “\(names[0])”?", table: "Core", comment: "Delete confirmation for one item; %@ is its path")
            : String(localized: "Delete \(names.count) items?", table: "Core", comment: "Delete confirmation for several items; plural")
    }

    public var details: String {
        var lines: [String] = []
        if names.count > 1 { lines += Self.list(names) + [""] }
        lines.append(names.count == 1 ? String(localized: "It will be moved to the Trash.", table: "Core", comment: "Delete confirmation details, one item") : String(localized: "They will be moved to the Trash.", table: "Core", comment: "Delete confirmation details, several items"))
        if !unsaved.isEmpty {
            lines += ["", String(localized: "Unsaved changes in open files will be lost:", table: "Core", comment: "Delete confirmation details, followed by a file list")] + Self.list(unsaved)
        }
        return lines.joined(separator: "\n")
    }

    private static func list(_ names: [String]) -> [String] {
        var lines = Array(names.prefix(listLimit))
        if names.count > listLimit { lines.append(String(localized: "…and \(names.count - listLimit) more", table: "Core", comment: "Tail of a shortened file list; %lld is the number of hidden names")) }
        return lines
    }
}

/// Диалоги файловых операций (выходной порт `ProjectFileOperations`). `nil` — пользователь отменил.
@MainActor
public protocol FileOperationPrompting: AnyObject {
    func askName(_ prompt: NamePrompt) async -> String?
    func askDirectory(_ prompt: DirectoryPrompt) async -> String?
    func askCopy(_ prompt: CopyPrompt) async -> CopyRequest?
    func confirmDelete(_ prompt: DeletePrompt) async -> Bool
    func showError(_ message: String) async
}
