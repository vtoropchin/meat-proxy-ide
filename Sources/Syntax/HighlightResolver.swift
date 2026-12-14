import Core

/// Какой паттерн побеждает, если несколько захватывают один и тот же узел и равны по
/// конкретности (см. `HighlightCapture.specificity`). Большинство запросов (tree-sitter-python,
/// -javascript, -rust, nvim-treesitter) ставят общие правила вроде `(identifier) @variable`
/// в начало, уточнения — после: побеждает последний. tree-sitter-go — наоборот.
enum CapturePrecedence: Sendable {
    case lastPatternWins
    case firstPatternWins
}

/// Что делать с захватом запроса подсветки.
enum CaptureClass: Equatable, Sendable {
    /// Раскрасить классом.
    case kind(SyntaxKind)
    /// Показать обычным цветом: перекрывает окраску внешнего узла (переменная в интерполяции).
    case plain
    /// Служебный захват (`@spell`, `@embedded`…): на окраску не влияет.
    case ignored

    /// Имя захвата (`keyword.function`, `string.special`…) → класс. Сначала самое длинное
    /// совпадение по префиксу компонент: `type.builtin` раньше `type`.
    init(captureName: String) {
        var components = captureName.split(separator: ".").map(String.init)
        while !components.isEmpty {
            if let known = Self.table[components.joined(separator: ".")] {
                self = known
                return
            }
            components.removeLast()
        }
        self = .plain
    }

    private static let table: [String: CaptureClass] = [
        // Служебные захваты nvim-treesitter и инъекции.
        "spell": .ignored, "nospell": .ignored, "none": .ignored, "conceal": .ignored, "embedded": .ignored,
        // `@clean` в запросе make — только аргумент предиката `#match?`.
        "clean": .ignored,
        "keyword": .kind(.keyword), "conditional": .kind(.keyword), "repeat": .kind(.keyword),
        "include": .kind(.keyword), "exception": .kind(.keyword), "storageclass": .kind(.keyword),
        "boolean": .kind(.keyword), "type.qualifier": .kind(.keyword),
        // Встроенные константы (true, null, None) и self/this в стиле JetBrains — цветом ключевых слов.
        "constant.builtin": .kind(.keyword), "variable.builtin": .kind(.keyword),
        "type.builtin": .kind(.keyword), "tag": .kind(.keyword),
        "string": .kind(.string), "character": .kind(.string), "escape": .kind(.string),
        "text.literal": .kind(.string),
        "number": .kind(.number), "float": .kind(.number),
        "comment": .kind(.comment),
        "type": .kind(.type), "constructor": .kind(.type), "module": .kind(.type), "namespace": .kind(.type),
        "function": .kind(.function), "method": .kind(.function),
        "text.uri": .kind(.function), "text.reference": .kind(.function),
        "property": .kind(.property), "field": .kind(.property), "variable.member": .kind(.property),
        "label": .kind(.constant),
        "constant": .kind(.constant), "attribute": .kind(.attribute),
        "operator": .kind(.operator), "keyword.operator": .kind(.keyword),
        "text.title": .kind(.keyword),
        // Выделение в Markdown: своего токена в теме нет, цвет окружения сохраняется.
        "text.emphasis": .ignored, "text.strong": .ignored,
    ]
}

/// Захват узла: участок текста (UTF-16), номер паттерна, класс.
struct HighlightCapture: Equatable, Sendable {
    var range: Range<Int>
    var pattern: Int
    var captureClass: CaptureClass
    /// Конкретность паттерна — глубина вложенности его узлов: `(call function: (attribute
    /// attribute: (identifier) @function.method))` конкретнее `(identifier) @variable`.
    /// Порядок паттернов в запросах грамматик не единообразен, конкретность — да.
    var specificity: Int = 0
}

/// Сведение захватов запроса в непересекающиеся участки.
///
/// Один и тот же узел: побеждает более конкретный паттерн, при равенстве — по правилу языка
/// (`CapturePrecedence`). Вложенные
/// узлы: внутренний перекрывает внешний (строка внутри вызова, переменная внутри интерполяции).
struct HighlightResolver {
    /// Окраска каждой единицы UTF-16: 0 — обычный текст, иначе индекс класса + 1.
    private var paint: [UInt8]

    init(length: Int) {
        paint = Array(repeating: 0, count: max(length, 0))
    }

    /// Окраска прошлой версии текста, сдвинутая под правку: участок правки — обычный текст,
    /// его и изменившиеся участки вызывающий раскрашивает заново.
    init(previous: [UInt8], edit: TextEdit) {
        var paint = previous
        let start = min(edit.start, paint.count)
        let oldEnd = min(max(edit.oldEnd, start), paint.count)
        paint.replaceSubrange(start..<oldEnd, with: repeatElement(0, count: max(edit.newEnd - edit.start, 0)))
        self.paint = paint
    }

    /// Готовая окраска (текст не менялся).
    init(painted: [UInt8]) {
        paint = painted
    }

    /// Окраска по единицам UTF-16 (для кэша между вызовами).
    var storage: [UInt8] { paint }

    var length: Int { paint.count }

    /// Сбросить участок в обычный текст перед повторной раскраской.
    mutating func clear(_ range: Range<Int>) {
        let lower = min(max(range.lowerBound, 0), paint.count)
        let upper = min(max(range.upperBound, lower), paint.count)
        for index in lower..<upper { paint[index] = 0 }
    }

    /// Нанести захваты одного разбора. `plainOverrides`: `.plain` стирает окраску внешнего узла
    /// (для основного языка); для инъекции `false` — она только добавляет цвет.
    /// `limit` — красить только внутри участка (повторная раскраска изменившейся части: захваты
    /// узлов, пересекающих участок, приходят целиком, а снаружи окраска уже верна).
    mutating func apply(
        _ captures: [HighlightCapture], precedence: CapturePrecedence = .lastPatternWins,
        plainOverrides: Bool = true,
        limit: Range<Int>? = nil
    ) {
        var winners: [Range<Int>: HighlightCapture] = [:]
        for capture in captures where capture.captureClass != .ignored && !capture.range.isEmpty {
            if let current = winners[capture.range] {
                let keepsCurrent = if current.specificity != capture.specificity {
                    current.specificity > capture.specificity
                } else {
                    switch precedence {
                    case .lastPatternWins: current.pattern > capture.pattern
                    case .firstPatternWins: current.pattern < capture.pattern
                    }
                }
                if keepsCurrent { continue }
            }
            winners[capture.range] = capture
        }
        // Внешние узлы раньше внутренних: начало по возрастанию, длина по убыванию.
        let ordered = winners.values.sorted {
            $0.range.lowerBound != $1.range.lowerBound
                ? $0.range.lowerBound < $1.range.lowerBound : $0.range.count > $1.range.count
        }
        let boundLower = min(max(limit?.lowerBound ?? 0, 0), paint.count)
        let boundUpper = min(max(limit?.upperBound ?? paint.count, boundLower), paint.count)
        for capture in ordered {
            let value: UInt8
            switch capture.captureClass {
            case .kind(let kind): value = Self.code(kind)
            case .plain:
                guard plainOverrides else { continue }
                value = 0
            case .ignored: continue
            }
            let lower = min(max(capture.range.lowerBound, boundLower), boundUpper)
            let upper = min(max(capture.range.upperBound, lower), boundUpper)
            for index in lower..<upper { paint[index] = value }
        }
    }

    /// Непрерывные участки одного класса, по возрастанию.
    var spans: [SyntaxSpan] {
        var result: [SyntaxSpan] = []
        var index = 0
        while index < paint.count {
            let value = paint[index]
            var end = index + 1
            while end < paint.count, paint[end] == value { end += 1 }
            if value != 0 { result.append(SyntaxSpan(range: index..<end, kind: Self.kinds[Int(value) - 1])) }
            index = end
        }
        return result
    }

    private static let kinds = SyntaxKind.allCases

    private static func code(_ kind: SyntaxKind) -> UInt8 {
        UInt8(kinds.firstIndex(of: kind)! + 1)
    }
}
