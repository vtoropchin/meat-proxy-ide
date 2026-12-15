import Core
import Foundation
import SwiftTreeSitter
import TreeSitter

/// Подсветка синтаксиса на tree-sitter: реализует порт Core `SyntaxHighlighting`.
///
/// Работа инкрементальная. Для недавних файлов хранятся дерево и раскраска прошлого вызова;
/// правка восстанавливается сравнением с прошлым текстом (`TextEdit`), tree-sitter переразбирает
/// только задетые узлы, а запрос подсветки выполняется лишь по участку правки и участкам,
/// где изменилась структура дерева. Грамматики и запросы загружаются лениво, по первому файлу
/// языка.
public actor TreeSitterHighlighter: SyntaxHighlighting {
    /// Сколько файлов держат дерево разбора (вкладки редактора, стороны диффа); 0 — деревья не
    /// хранятся, каждый вызов разбирает текст с нуля (просмотр без правки: диффы).
    private let cacheLimit: Int
    /// Суммарная длина (UTF-16) текстов в кэше: дерево разбора в разы больше текста, поэтому
    /// память ограничивается объёмом, а не только числом файлов.
    private let cacheBudget: Int
    /// Длиннее (в UTF-16) не подсвечивается: разбор и раскраска огромных файлов не стоят памяти.
    private let maxLength: Int

    private var engines: [SyntaxLanguage: LanguageEngine] = [:]
    private var failedLanguages: Set<SyntaxLanguage> = []
    private var cache: [RepoPath: ParsedText] = [:]
    /// Порядок использования для вытеснения: последний — самый свежий.
    private var recent: [RepoPath] = []

    /// Экземпляр держит свой кэш и свою очередь: редактору и диффу нужны разные, чтобы
    /// стороны диффа не вытесняли деревья вкладок и не задерживали подсветку правки.
    public init(cacheLimit: Int = 6, cacheBudget: Int = 1_000_000, maxLength: Int = 1_000_000) {
        self.cacheLimit = max(cacheLimit, 0)
        self.cacheBudget = cacheBudget
        self.maxLength = maxLength
    }

    /// Фрагмент PHP без открывающего тега грамматика считает HTML-текстом: тег дописывается
    /// спереди, раскраска сдвигается обратно.
    public func highlightFragment(_ text: String, path: RepoPath) async -> [SyntaxSpan] {
        guard SyntaxLanguage(path: path, text: text) == .php, !text.hasPrefix("<?") else {
            return await highlight(text, path: path)
        }
        let prefix = "<?php "
        let shift = prefix.utf16.count
        return await highlight(prefix + text, path: path).compactMap { span in
            guard span.range.upperBound > shift else { return nil }
            let lower = max(span.range.lowerBound, shift) - shift
            return SyntaxSpan(range: lower ..< span.range.upperBound - shift, kind: span.kind)
        }
    }

    public func highlight(_ text: String, path: RepoPath) async -> [SyntaxSpan] {
        guard let language = SyntaxLanguage(path: path, text: text), let engine = engine(for: language) else { return [] }
        let units = Array(text.utf16)
        guard units.count <= maxLength, !Task.isCancelled else { return [] }

        // Дерево прошлого разбора правка меняет на месте: из кэша оно уходит до конца работы.
        let previous = cache[path].flatMap { $0.language == language ? $0 : nil }
        forget(path)
        let context = Self.predicateContext(text)
        let tree: MutableTree
        let resolver: HighlightResolver
        if let previous, previous.units == units {
            tree = previous.tree
            resolver = HighlightResolver(painted: previous.paint)
        } else if let previous, language.inlineInjection == nil,
            let edit = TextEdit(old: previous.units, new: units)
        {
            guard let result = engine.reparse(previous: previous, edit: edit, units: units, text: text) else { return [] }
            tree = result.tree
            var repaint = HighlightResolver(previous: previous.paint, edit: edit)
            for region in result.regions {
                repaint.clear(region)
                repaint.apply(
                    engine.captures(in: tree, context: context, range: region), precedence: language.precedence,
                    limit: region)
            }
            resolver = repaint
        } else {
            guard let parsed = engine.parse(text) else { return [] }
            tree = parsed
            resolver = fullPaint(language: language, engine: engine, tree: tree, text: text, context: context, length: units.count)
        }
        remember(ParsedText(language: language, units: units, tree: tree, paint: resolver.storage), for: path)
        return resolver.spans
    }

    /// Забыть дерево файла (например, вкладка закрыта). Необязательно: кэш ограничен сам.
    public func forget(_ path: RepoPath) {
        cache[path] = nil
        recent.removeAll { $0 == path }
    }

    private func fullPaint(
        language: SyntaxLanguage, engine: LanguageEngine, tree: MutableTree, text: String,
        context: SwiftTreeSitter.Predicate.Context, length: Int
    ) -> HighlightResolver {
        var resolver = HighlightResolver(length: length)
        resolver.apply(engine.captures(in: tree, context: context), precedence: language.precedence)
        if let injection = language.inlineInjection, let inner = self.engine(for: injection.language) {
            let ranges = engine.ranges(ofNodeType: injection.nodeType, in: tree)
            if !ranges.isEmpty, let innerTree = inner.parse(text, includedRanges: ranges) {
                resolver.apply(
                    inner.captures(in: innerTree, context: context), precedence: injection.language.precedence,
                    plainOverrides: false)
            }
        }
        return resolver
    }

    /// Сколько файлов сейчас держат дерево (для тестов бюджета памяти).
    var cachedFileCount: Int { cache.count }

    private func remember(_ parsed: ParsedText, for path: RepoPath) {
        guard cacheLimit > 0 else { return }
        cache[path] = parsed
        recent.removeAll { $0 == path }
        recent.append(path)
        var total = cache.values.reduce(0) { $0 + $1.units.count }
        // Самый свежий файл остаётся всегда: без него правка в нём переразбиралась бы целиком.
        while recent.count > 1, recent.count > cacheLimit || total > cacheBudget {
            let evicted = recent.removeFirst()
            total -= cache[evicted]?.units.count ?? 0
            cache[evicted] = nil
        }
    }

    private func engine(for language: SyntaxLanguage) -> LanguageEngine? {
        if let engine = engines[language] { return engine }
        guard !failedLanguages.contains(language) else { return nil }
        do {
            let engine = try LanguageEngine(language)
            engines[language] = engine
            return engine
        } catch {
            failedLanguages.insert(language)
            return nil
        }
    }

    /// Текст для предикатов запросов (`#match?`, `#eq?`): одна копия в UTF-16 на вызов.
    private static func predicateContext(_ text: String) -> SwiftTreeSitter.Predicate.Context {
        let string = NSString(string: text)
        return SwiftTreeSitter.Predicate.Context(textProvider: { range, _ in
            guard range.location >= 0, NSMaxRange(range) <= string.length else { return nil }
            return string.substring(with: range)
        })
    }
}

/// Прошлый вызов для файла: текст, дерево и раскраска — основа инкрементальной работы.
private struct ParsedText {
    var language: SyntaxLanguage
    var units: [UInt16]
    var tree: MutableTree
    /// Раскраска этой версии (`HighlightResolver.storage`).
    var paint: [UInt8]
}

/// Грамматика, парсер и скомпилированный запрос подсветки одного языка.
private final class LanguageEngine {
    let language: SyntaxLanguage
    private let parser: Parser
    private let query: Query
    /// Класс по номеру захвата запроса: имя разбирается один раз, а не на каждый захват.
    private let classes: [CaptureClass]
    /// Захваты `constant.builtin`: у части грамматик (Rust) так помечены и числа, и true/false.
    private let builtinConstants: Set<Int>
    /// Конкретность каждого паттерна запроса (`patternDepths`).
    private let specificity: [Int]

    init(_ language: SyntaxLanguage) throws {
        self.language = language
        let grammar = Language(language: language.grammar)
        parser = Parser()
        try parser.setLanguage(grammar)
        let query = try Query(language: grammar, data: Data(language.highlightQuery.utf8))
        self.query = query
        let names = (0..<query.captureCount).map { query.captureName(for: $0) ?? "" }
        classes = names.map { CaptureClass(captureName: $0) }
        builtinConstants = Set(names.indices.filter { names[$0] == "constant.builtin" })
        specificity = Self.patternDepths(language.highlightQuery, grammar: language.grammar, count: query.patternCount)
    }

    /// Разбор с нуля; `includedRanges` — только внутри участков (инъекция).
    func parse(_ text: String, includedRanges ranges: [SwiftTreeSitter.TSRange] = []) -> MutableTree? {
        parser.includedRanges = ranges
        defer { parser.includedRanges = [] }
        return parser.parse(text)
    }

    /// Инкрементальный разбор после одной правки. `regions` — участки (UTF-16), которые надо
    /// раскрасить заново: сама правка и места, где изменилась структура дерева; края расширены
    /// до границ строк, соседние участки слиты.
    func reparse(
        previous: ParsedText, edit: TextEdit, units: [UInt16], text: String
    ) -> (tree: MutableTree, regions: [Range<Int>])? {
        let oldTree = previous.tree
        oldTree.edit(Self.inputEdit(edit, old: previous.units, new: units))
        parser.includedRanges = []
        guard let tree = parser.parse(tree: oldTree, string: text) else { return nil }
        var regions = [edit.start..<edit.newEnd]
        for changed in oldTree.changedRanges(from: tree) {
            regions.append(Int(changed.bytes.lowerBound / 2)..<Int((changed.bytes.upperBound + 1) / 2))
        }
        return (tree, Self.lineAligned(regions, in: units))
    }

    /// Захваты запроса подсветки; `range` — только узлы, пересекающие участок (UTF-16).
    func captures(
        in tree: MutableTree, context: SwiftTreeSitter.Predicate.Context, range: Range<Int>? = nil
    ) -> [HighlightCapture] {
        var result: [HighlightCapture] = []
        let cursor = query.execute(in: tree)
        if let range {
            cursor.setByteRange(range: UInt32(range.lowerBound * 2)..<UInt32(range.upperBound * 2))
        }
        for match in cursor.resolve(with: context) {
            for capture in match.captures {
                let nodeRange = capture.range
                guard nodeRange.location != NSNotFound, classes.indices.contains(capture.index) else { continue }
                var captureClass = classes[capture.index]
                if builtinConstants.contains(capture.index), Self.isNumeric(capture.node.nodeType) {
                    captureClass = .kind(.number)
                }
                result.append(HighlightCapture(
                    range: nodeRange.location..<(nodeRange.location + nodeRange.length),
                    pattern: capture.patternIndex, captureClass: captureClass,
                    specificity: specificity.indices.contains(capture.patternIndex) ? specificity[capture.patternIndex] : 0))
            }
        }
        return result
    }

    /// Конкретность каждого паттерна: наибольшая вложенность узлов `(…)` в его исходнике.
    /// `(identifier) @variable` — 1, `(attribute attribute: (identifier) @property)` — 2;
    /// список альтернатив `[(a) (b) (c)] @string` остаётся 1, сколько бы их ни было.
    /// Границы паттернов — через C API: SwiftTreeSitter их не отдаёт.
    private static func patternDepths(_ source: String, grammar: OpaquePointer, count: Int) -> [Int] {
        var errorOffset: UInt32 = 0
        var errorType = TSQueryErrorNone
        let utf8 = Array(source.utf8)
        let raw = utf8.withUnsafeBufferPointer { buffer in
            buffer.baseAddress!.withMemoryRebound(to: CChar.self, capacity: buffer.count) {
                ts_query_new(grammar, $0, UInt32(buffer.count), &errorOffset, &errorType)
            }
        }
        guard let raw else { return Array(repeating: 0, count: count) }
        defer { ts_query_delete(raw) }
        let patterns = Int(ts_query_pattern_count(raw))
        return (0..<count).map { index in
            guard index < patterns else { return 0 }
            let start = Int(ts_query_start_byte_for_pattern(raw, UInt32(index)))
            let end = Int(ts_query_end_byte_for_pattern(raw, UInt32(index)))
            guard start <= end, end <= utf8.count else { return 0 }
            return nodeDepth(utf8[start..<end])
        }
    }

    /// Наибольшая вложенность круглых скобок вне строк и комментариев.
    static func nodeDepth(_ source: ArraySlice<UInt8>) -> Int {
        var depth = 0
        var deepest = 0
        var index = source.startIndex
        while index < source.endIndex {
            switch source[index] {
            case UInt8(ascii: "\""):
                index += 1
                while index < source.endIndex, source[index] != UInt8(ascii: "\"") {
                    if source[index] == UInt8(ascii: "\\") { index += 1 }
                    index += 1
                }
            case UInt8(ascii: ";"):
                while index < source.endIndex, source[index] != UInt8(ascii: "\n") { index += 1 }
            case UInt8(ascii: "("):
                depth += 1
                deepest = max(deepest, depth)
            case UInt8(ascii: ")"):
                depth -= 1
            default:
                break
            }
            index += 1
        }
        return deepest
    }

    private static func isNumeric(_ nodeType: String?) -> Bool {
        guard let nodeType else { return false }
        return nodeType.contains("integer") || nodeType.contains("float") || nodeType.contains("number")
    }

    /// Участки всех узлов типа `type` (для инъекции).
    func ranges(ofNodeType type: String, in tree: MutableTree) -> [SwiftTreeSitter.TSRange] {
        guard let root = tree.rootNode else { return [] }
        var ranges: [SwiftTreeSitter.TSRange] = []
        var stack: [Node] = [root]
        while let node = stack.popLast() {
            if node.nodeType == type {
                ranges.append(node.tsRange)
                continue
            }
            for index in stride(from: node.childCount - 1, through: 0, by: -1) {
                if let child = node.child(at: index) { stack.append(child) }
            }
        }
        return ranges.sorted { $0.bytes.lowerBound < $1.bytes.lowerBound }
    }

    /// Участки, расширенные до целых строк, отсортированные и слитые.
    static func lineAligned(_ regions: [Range<Int>], in units: [UInt16]) -> [Range<Int>] {
        let aligned = regions.map { region -> Range<Int> in
            var lower = min(max(region.lowerBound, 0), units.count)
            var upper = min(max(region.upperBound, lower), units.count)
            while lower > 0, units[lower - 1] != 0x0A { lower -= 1 }
            while upper < units.count, units[upper] != 0x0A { upper += 1 }
            return lower..<upper
        }.sorted { $0.lowerBound < $1.lowerBound }
        var merged: [Range<Int>] = []
        for region in aligned {
            if let last = merged.last, region.lowerBound <= last.upperBound + 1 {
                merged[merged.count - 1] = last.lowerBound..<max(last.upperBound, region.upperBound)
            } else {
                merged.append(region)
            }
        }
        return merged
    }

    /// Правка в координатах tree-sitter: байты UTF-16LE (по 2 на единицу).
    private static func inputEdit(_ edit: TextEdit, old: [UInt16], new: [UInt16]) -> InputEdit {
        let start = TextEdit.position(of: edit.start, in: new)
        let oldEnd = TextEdit.position(of: edit.oldEnd, in: old)
        let newEnd = TextEdit.position(of: edit.newEnd, in: new)
        return InputEdit(
            startByte: edit.start * 2, oldEndByte: edit.oldEnd * 2, newEndByte: edit.newEnd * 2,
            startPoint: Point(row: start.row, column: start.column * 2),
            oldEndPoint: Point(row: oldEnd.row, column: oldEnd.column * 2),
            newEndPoint: Point(row: newEnd.row, column: newEnd.column * 2))
    }
}

/// Доступ к подсчёту конкретности для тестов (движок языка закрыт).
enum LanguageEngineDepth {
    static func depth(_ source: String) -> Int { LanguageEngine.nodeDepth(Array(source.utf8)[...]) }
}
