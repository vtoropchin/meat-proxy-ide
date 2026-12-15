/// Точка подключения подсветки синтаксиса (задача tree-sitter). Реализация — адаптер во
/// внешнем модуле, передаётся редактору из Main. Без неё текст показывается одним цветом.
public protocol SyntaxHighlighting: Sendable {
    /// Раскраска всего текста файла. Вызывается вне главного потока после загрузки и
    /// после правок (с задержкой); отмена задачи — результат больше не нужен.
    func highlight(_ text: String, path: RepoPath) async -> [SyntaxSpan]

    /// Раскраска фрагмента файла `path` — отдельных строк кода без начала файла (списки
    /// Usages). Адаптер достраивает то, без чего грамматика не узнаёт код (PHP — `<?php`).
    func highlightFragment(_ text: String, path: RepoPath) async -> [SyntaxSpan]
}

extension SyntaxHighlighting {
    public func highlightFragment(_ text: String, path: RepoPath) async -> [SyntaxSpan] {
        await highlight(text, path: path)
    }
}

/// Участок текста одного синтаксического класса.
public struct SyntaxSpan: Equatable, Sendable {
    /// Смещения в UTF-16 (как у `NSString`/`NSTextStorage`): [начало, конец).
    public var range: Range<Int>
    public var kind: SyntaxKind

    public init(range: Range<Int>, kind: SyntaxKind) {
        self.range = range
        self.kind = kind
    }
}

/// Синтаксический класс; UI переводит его в токен темы `syntax*`.
public enum SyntaxKind: Equatable, Sendable, CaseIterable {
    case keyword, string, number, comment, type, function, property, constant, attribute, `operator`
}
