/// История сообщений коммитов проекта: последние сначала, без повторов.
public struct CommitMessageHistory: Equatable, Sendable {
    public static let limit = 20

    public private(set) var messages: [String]

    public init(messages: [String] = []) {
        self.messages = []
        for message in messages.reversed() { record(message) }
    }

    /// Запомнить сообщение: пустое не запоминается, повтор поднимается наверх.
    public mutating func record(_ message: String) {
        let normalized = Self.normalize(message)
        guard !normalized.isEmpty else { return }
        messages.removeAll { $0 == normalized }
        messages.insert(normalized, at: 0)
        if messages.count > Self.limit { messages.removeLast(messages.count - Self.limit) }
    }

    /// Хвостовые пробелы и переводы строк срезаются; начало сохраняется как есть.
    public static func normalize(_ message: String) -> String {
        var scalars = Substring(message)
        while let last = scalars.last, last.isWhitespace { scalars.removeLast() }
        return String(scalars)
    }

    /// Сообщение без текста (только пробелы и переводы строк).
    public static func isBlank(_ message: String) -> Bool {
        message.allSatisfy(\.isWhitespace)
    }
}

/// Хранилище истории сообщений между запусками, по проекту. Реализация — в Main.
@MainActor
public protocol CommitMessageHistoryStore: AnyObject, Sendable {
    func loadMessages(for root: RepositoryRoot) -> [String]
    func saveMessages(_ messages: [String], for root: RepositoryRoot)
}

/// Хранилище в памяти: для тестов и окон без сохранения.
@MainActor
public final class InMemoryCommitMessageHistoryStore: CommitMessageHistoryStore {
    private var storage: [RepositoryRoot: [String]] = [:]

    public init() {}

    public func loadMessages(for root: RepositoryRoot) -> [String] { storage[root] ?? [] }

    public func saveMessages(_ messages: [String], for root: RepositoryRoot) { storage[root] = messages }
}
