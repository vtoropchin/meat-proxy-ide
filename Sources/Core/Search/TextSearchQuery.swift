/// Запрос Find in Files: текст и параметры поиска по содержимому файлов проекта.
public struct TextSearchQuery: Equatable, Sendable {
    /// Искомый текст или регулярное выражение (`isRegex`).
    public var pattern: String
    /// Учитывать регистр (Aa).
    public var isCaseSensitive: Bool
    /// Только целые слова (W).
    public var isWholeWord: Bool
    /// `pattern` — регулярное выражение (.*), иначе — буквальный текст.
    public var isRegex: Bool
    /// Маска файлов: `*.swift, !*Tests*` (пусто — все файлы).
    public var fileMask: FileMask

    public init(
        pattern: String = "", isCaseSensitive: Bool = false, isWholeWord: Bool = false, isRegex: Bool = false,
        fileMask: FileMask = FileMask()
    ) {
        self.pattern = pattern
        self.isCaseSensitive = isCaseSensitive
        self.isWholeWord = isWholeWord
        self.isRegex = isRegex
        self.fileMask = fileMask
    }

    /// Искать нечего: пустой текст ничего не ищет (как в JetBrains).
    public var isEmpty: Bool { pattern.isEmpty }
}

/// Маска файлов в форме JetBrains: шаблоны через запятую, `!` в начале исключает.
///
/// Шаблон без `/` (`*.swift`, `Tests`) сравнивается с именем файла или каталога на любой
/// глубине (каталог — со всем содержимым), шаблон с `/` (`Sources/**/*.swift`) — с путём от
/// корня проекта. Пустые элементы пропускаются.
public struct FileMask: Equatable, Sendable {
    public struct Pattern: Equatable, Sendable {
        public var glob: String
        public var isExcluded: Bool

        public init(_ glob: String, isExcluded: Bool = false) {
            self.glob = glob
            self.isExcluded = isExcluded
        }

        /// Шаблон относится к пути от корня, а не к имени файла.
        public var isPathPattern: Bool { glob.contains("/") }
    }

    /// Исходный текст поля маски.
    public var text: String

    public init(_ text: String = "") {
        self.text = text
    }

    /// Разобранные шаблоны в порядке ввода.
    public var patterns: [Pattern] {
        text.split(separator: ",").compactMap { item in
            var glob = Substring(item)
            while glob.first?.isWhitespace == true { glob.removeFirst() }
            while glob.last?.isWhitespace == true { glob.removeLast() }
            let isExcluded = glob.first == "!"
            if isExcluded { glob.removeFirst() }
            // Ведущий `/` якорит шаблон в корне; `./` — то же самое.
            while glob.hasPrefix("./") { glob.removeFirst(2) }
            guard !glob.isEmpty, glob != "/" else { return nil }
            return Pattern(String(glob), isExcluded: isExcluded)
        }
    }

    public var isEmpty: Bool { patterns.isEmpty }
}
