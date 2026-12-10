/// Строка файла с совпадениями запроса.
///
/// Смещения — в единицах UTF-16 (как колонки редактора). Превью — строка без отступа,
/// длинная строка обрезается вокруг первого совпадения (`…` по краям обрезки).
public struct TextSearchMatch: Equatable, Sendable {
    public var path: RepoPath
    /// Номер строки с единицы.
    public var line: Int
    /// Колонка первого совпадения в исходной строке, с единицы (UTF-16).
    public var column: Int
    /// Текст строки для показа.
    public var preview: String
    /// Совпадения внутри `preview` (UTF-16), по возрастанию, непустые.
    public var previewRanges: [Range<Int>]

    public init(path: RepoPath, line: Int, column: Int, preview: String, previewRanges: [Range<Int>]) {
        self.path = path
        self.line = line
        self.column = column
        self.preview = preview
        self.previewRanges = previewRanges
    }

    /// Позиция перехода в редакторе: начало первого совпадения.
    public var position: TextPosition { TextPosition(line: line, column: column) }

    /// Самая длинная показываемая часть строки (UTF-16).
    public static let previewLimit = 240
    /// Сколько текста оставить перед первым совпадением при обрезке.
    static let leadingContext = 40

    /// Совпадение по полной строке файла: `ranges` — совпадения в `lineText` (UTF-16, любые;
    /// пустые и выходящие за строку отбрасываются). Без совпадений колонка — 1.
    public init(path: RepoPath, line: Int, lineText: String, ranges: [Range<Int>]) {
        let units = Array(lineText.utf16)
        let valid = ranges
            .compactMap { range -> Range<Int>? in
                let lower = max(0, range.lowerBound)
                let upper = min(units.count, range.upperBound)
                return lower < upper ? lower..<upper : nil
            }
            .sorted { $0.lowerBound < $1.lowerBound }
        let firstMatch = valid.first?.lowerBound ?? 0

        // Отступ не показывается; совпадение внутри отступа (поиск пробелов) — показывается.
        var start = 0
        while start < firstMatch, units[start] == 0x20 || units[start] == 0x09 { start += 1 }
        if firstMatch - start > Self.leadingContext { start = firstMatch - Self.leadingContext }
        var end = min(units.count, start + Self.previewLimit)
        // Не резать суррогатную пару.
        if start > 0, start < units.count, UTF16.isTrailSurrogate(units[start]) { start += 1 }
        if end < units.count, end > start, UTF16.isLeadSurrogate(units[end - 1]) { end -= 1 }
        // Хвостовые пробелы и перевод строки не нужны.
        while end > start, units[end - 1] == 0x20 || units[end - 1] == 0x09 || units[end - 1] == 0x0D { end -= 1 }

        let clipsStart = start > 0 && start > Self.leadingIndent(units)
        let clipsEnd = end < Self.trimmedLength(units)
        let prefix = clipsStart ? 1 : 0
        var text = String(decoding: units[start..<end], as: UTF16.self)
        if clipsStart { text = "…" + text }
        if clipsEnd { text += "…" }
        let shifted = valid.compactMap { range -> Range<Int>? in
            let lower = max(range.lowerBound, start)
            let upper = min(range.upperBound, end)
            guard lower < upper else { return nil }
            return (lower - start + prefix)..<(upper - start + prefix)
        }
        self.init(path: path, line: line, column: firstMatch + 1, preview: text, previewRanges: shifted)
    }

    private static func leadingIndent(_ units: [UInt16]) -> Int {
        units.prefix { $0 == 0x20 || $0 == 0x09 }.count
    }

    private static func trimmedLength(_ units: [UInt16]) -> Int {
        var end = units.count
        while end > 0, units[end - 1] == 0x20 || units[end - 1] == 0x09 || units[end - 1] == 0x0D { end -= 1 }
        return end
    }
}

/// Совпадения одного файла в порядке строк.
public struct FileSearchMatches: Equatable, Sendable, Identifiable {
    public var path: RepoPath
    public var matches: [TextSearchMatch]

    public init(path: RepoPath, matches: [TextSearchMatch]) {
        self.path = path
        self.matches = matches
    }

    public var id: RepoPath { path }
}

/// Поиск не выполнен: неверное регулярное выражение, сбой инструмента поиска.
public struct TextSearchError: Error, Equatable, Sendable {
    public var message: String

    public init(message: String) {
        self.message = message
    }
}

/// Порт поиска по содержимому файлов проекта (ripgrep, git grep).
///
/// Совпадения приходят пачками по мере нахождения; совпадения одного файла идут подряд.
/// Игнорируемые git файлы и бинарные файлы не просматриваются. Отмена — прекращение чтения
/// потока (отмена задачи-потребителя): адаптер останавливает свой процесс. Ошибка
/// поиска — `TextSearchError` в конце потока (найденное до неё остаётся).
public protocol TextSearching: Sendable {
    func search(_ query: TextSearchQuery) -> AsyncThrowingStream<[TextSearchMatch], any Error>
}
