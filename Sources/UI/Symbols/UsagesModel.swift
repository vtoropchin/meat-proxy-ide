import Core
import Observation

/// Результаты Find Usages для панели Usages: определение, группы по файлам, строки с текстом строки.
@MainActor
@Observable
public final class UsagesModel {
    public struct Row: Identifiable, Equatable, Sendable {
        public var occurrence: SymbolOccurrence
        /// Строка кода с подсветкой; пустая, если файл не прочитался.
        public var line: SymbolPreviewLine
        public var id: SymbolOccurrence { occurrence }
        /// Текст строки без отступов.
        public var preview: String { line.text }

        public init(occurrence: SymbolOccurrence, line: SymbolPreviewLine) {
            self.occurrence = occurrence
            self.line = line
        }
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
        case .idle: String(localized: "Usages", table: "UIWorkspace", comment: "Usages panel title")
        case .searching(let name): String(localized: "Searching usages of \(name)…", table: "UIWorkspace", comment: "Usages panel title; %@ is a symbol name")
        case .results:
            definition.map { String(localized: "Usages of \($0.name) — \(count)", table: "UIWorkspace", comment: "Usages panel title; symbol name and count") } ?? String(localized: "Usages", table: "UIWorkspace", comment: "Usages panel title")
        }
    }

    public func beginSearch(name: String) {
        state = .searching(name)
        groups = []
    }

    /// `previews` — строки кода по вхождениям; вхождения без записи показываются без текста.
    public func show(
        definition: SymbolOccurrence, usages: [SymbolOccurrence], previews: [SymbolOccurrence: SymbolPreviewLine]
    ) {
        self.definition = definition
        groups = usages.groupedByPath().map { group in
            Group(path: group.path, rows: group.items.map { Row(occurrence: $0, line: previews[$0] ?? .empty) })
        }
        state = .results
    }

    public func clear() {
        state = .idle
        definition = nil
        groups = []
    }
}

/// Строка кода в списках символов: текст без отступов, где в нём имя символа и раскраска.
public struct SymbolPreviewLine: Equatable, Sendable {
    public var text: String
    /// Имя символа в `text` (UTF-16); `nil` — не попало в строку (обрезано или файл изменился).
    public var match: Range<Int>?
    /// Раскраска `text` (UTF-16); пусто — без подсветки.
    public var spans: [SyntaxSpan]

    public init(text: String, match: Range<Int>? = nil, spans: [SyntaxSpan] = []) {
        self.text = text
        self.match = match
        self.spans = spans
    }

    public static let empty = SymbolPreviewLine(text: "")
}

/// Текст строки для списка: без отступов, не длиннее `limit` символов.
enum SymbolLinePreview {
    static let limit = 200

    /// Строка вхождения в `text` с положением имени; `nil` — такой строки нет.
    static func preview(of occurrence: SymbolOccurrence, in text: String) -> SymbolPreviewLine? {
        guard let (line, leading) = lineWithIndent(occurrence.line, in: text) else { return nil }
        let start = occurrence.column - leading
        let length = line.utf16.count
        let match = start >= 0 && start + occurrence.length <= length && occurrence.length > 0
            ? start ..< start + occurrence.length : nil
        return SymbolPreviewLine(text: line, match: match)
    }

    /// Строка `line` (с единицы) текста `text`; `nil` — такой строки нет.
    static func line(_ line: Int, in text: String) -> String? {
        lineWithIndent(line, in: text)?.text
    }

    /// Строка без отступов и длина срезанного отступа в UTF-16.
    static func lineWithIndent(_ line: Int, in text: String) -> (text: String, leading: Int)? {
        guard line >= 1 else { return nil }
        // По единицам UTF-16: "\r\n" в Swift — одна графема, `firstIndex(of: "\n")` её не находит.
        let units = text.utf16
        var current = 1
        var start = units.startIndex
        while current < line {
            guard let newline = units[start...].firstIndex(of: 0x0A) else { return nil }
            start = units.index(after: newline)
            current += 1
        }
        let end = units[start...].firstIndex(of: 0x0A) ?? units.endIndex
        let raw = Substring(text[start ..< end])
        let body = raw.drop { $0.isWhitespace }
        let leading = raw.utf16.count - body.utf16.count
        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
        return (String(trimmed.prefix(limit)), leading)
    }
}

/// Раскраска склеенных через `\n` строк — по строкам, смещения от начала каждой строки.
enum SymbolPreviewHighlight {
    static func split(_ spans: [SyntaxSpan], lines: [String]) -> [[SyntaxSpan]] {
        var result: [[SyntaxSpan]] = []
        var start = 0
        for line in lines {
            let end = start + line.utf16.count
            result.append(
                spans.compactMap { span in
                    let lower = max(span.range.lowerBound, start)
                    let upper = min(span.range.upperBound, end)
                    guard lower < upper else { return nil }
                    return SyntaxSpan(range: lower - start ..< upper - start, kind: span.kind)
                })
            start = end + 1
        }
        return result
    }
}
