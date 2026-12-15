import Core
import Observation

/// Результаты Find Usages для панели Usages: определение, группы по файлам, строки с текстом строки.
@MainActor
@Observable
public final class UsagesModel {
    public struct Row: Identifiable, Equatable, Sendable {
        public var occurrence: SymbolOccurrence
        /// Текст строки без отступов; пусто, если файл не прочитался.
        public var preview: String
        public var id: SymbolOccurrence { occurrence }
    }

    public struct Group: Identifiable, Equatable, Sendable {
        public var path: RepoPath
        public var rows: [Row]
        public var id: RepoPath { path }
    }

    public enum State: Equatable, Sendable {
        case idle
        case searching(String)
        case results
    }

    public private(set) var state: State = .idle
    public private(set) var definition: SymbolOccurrence?
    public private(set) var groups: [Group] = []

    public init() {}

    public var count: Int { groups.reduce(0) { $0 + $1.rows.count } }

    /// Заголовок панели: «Usages of name» и число находок.
    public var title: String {
        switch state {
        case .idle: "Usages"
        case .searching(let name): "Searching usages of \(name)…"
        case .results:
            definition.map { "Usages of \($0.name) — \(count)" } ?? "Usages"
        }
    }

    public func beginSearch(name: String) {
        state = .searching(name)
        groups = []
    }

    /// `previews` — текст строк по вхождениям; вхождения без записи показываются без текста.
    public func show(definition: SymbolOccurrence, usages: [SymbolOccurrence], previews: [SymbolOccurrence: String]) {
        self.definition = definition
        groups = usages.groupedByPath().map { group in
            Group(path: group.path, rows: group.items.map { Row(occurrence: $0, preview: previews[$0] ?? "") })
        }
        state = .results
    }

    public func clear() {
        state = .idle
        definition = nil
        groups = []
    }
}

/// Текст строки для списка: без отступов, не длиннее `limit` символов.
enum SymbolLinePreview {
    static let limit = 200

    /// Строка `line` (с единицы) текста `text`; `nil` — такой строки нет.
    static func line(_ line: Int, in text: String) -> String? {
        guard line >= 1 else { return nil }
        var current = 1
        var start = text.startIndex
        while current < line {
            guard let newline = text[start...].firstIndex(of: "\n") else { return nil }
            start = text.index(after: newline)
            current += 1
        }
        let end = text[start...].firstIndex(of: "\n") ?? text.endIndex
        let trimmed = text[start ..< end].trimmingCharacters(in: .whitespacesAndNewlines)
        return String(trimmed.prefix(limit))
    }
}
