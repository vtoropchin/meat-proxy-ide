import Core
import Foundation
import SwiftTreeSitter

/// Язык индекса символов: подмножество языков подсветки, для которых есть запросы (D1).
enum SymbolLanguage: CaseIterable, Sendable {
    case php, typescript, tsx, javascript, go, rust, python, swift

    init?(path: RepoPath) {
        switch SyntaxLanguage(path: path) {
        case .php: self = .php
        case .typescript: self = .typescript
        case .tsx: self = .tsx
        case .javascript: self = .javascript
        case .go: self = .go
        case .rust: self = .rust
        case .python: self = .python
        case .swift: self = .swift
        default: return nil
        }
    }

    var syntax: SyntaxLanguage {
        switch self {
        case .php: .php
        case .typescript: .typescript
        case .tsx: .tsx
        case .javascript: .javascript
        case .go: .go
        case .rust: .rust
        case .python: .python
        case .swift: .swift
        }
    }

    var query: String {
        switch self {
        case .php: SymbolQueries.php
        case .typescript, .tsx: SymbolQueries.typescript
        case .javascript: SymbolQueries.javascript
        case .go: SymbolQueries.go
        case .rust: SymbolQueries.rust
        case .python: SymbolQueries.python
        case .swift: SymbolQueries.swift
        }
    }

    /// Узлы-функции: границы видимости локальных переменных.
    var scopeTypes: Set<String> {
        switch self {
        case .php: ["function_definition", "method_declaration", "anonymous_function", "arrow_function"]
        case .typescript, .tsx, .javascript:
            ["function_declaration", "function_expression", "function", "arrow_function", "method_definition",
             "generator_function", "generator_function_declaration"]
        case .swift: ["function_declaration", "init_declaration", "lambda_literal"]
        case .go, .rust, .python: []
        }
    }

    /// Узлы-контейнеры и поле с именем контейнера.
    var containerTypes: [String: String] {
        switch self {
        case .php:
            ["class_declaration": "name", "interface_declaration": "name", "trait_declaration": "name",
             "enum_declaration": "name", "namespace_definition": "name"]
        case .typescript, .tsx:
            ["class_declaration": "name", "abstract_class_declaration": "name", "class": "name",
             "interface_declaration": "name", "enum_declaration": "name", "internal_module": "name",
             "module": "name"]
        case .javascript: ["class_declaration": "name", "class": "name"]
        case .go: ["type_spec": "name"]
        case .rust: ["impl_item": "type", "trait_item": "name", "mod_item": "name"]
        case .python: ["class_definition": "name"]
        case .swift: ["class_declaration": "name", "protocol_declaration": "name"]
        }
    }

    /// Вызов `Имя(…)` с заглавной буквы — создание объекта, а не функция (Swift, Python).
    var callWithCapitalIsClass: Bool { self == .swift || self == .python }
}

/// Извлечение символов на tree-sitter: реализует порт Core `SymbolExtracting`.
///
/// Актор: разбор идёт на его исполнителе, не на главном потоке. Грамматики и запросы
/// загружаются лениво; дерево разбора живёт только внутри одного вызова.
public actor TreeSitterSymbolExtractor: SymbolExtracting {
    /// Длиннее (в байтах UTF-8) не разбирается.
    private let maxBytes: Int
    /// Строка длиннее (в UTF-16) — минифицированный файл, не разбирается.
    private let maxLineLength: Int
    private var engines: [SymbolLanguage: SymbolEngine] = [:]
    private var failed: Set<SymbolLanguage> = []

    public init(maxBytes: Int = 1_048_576, maxLineLength: Int = 10_000) {
        self.maxBytes = maxBytes
        self.maxLineLength = maxLineLength
    }

    public nonisolated func supports(_ path: RepoPath) -> Bool {
        SymbolLanguage(path: path) != nil
    }

    public func occurrences(in text: String, path: RepoPath) async -> [SymbolOccurrence] {
        guard let language = SymbolLanguage(path: path), !Task.isCancelled, text.utf8.count <= maxBytes,
            let engine = engine(for: language)
        else { return [] }
        let units = Array(text.utf16)
        guard let lines = LineTable(units: units, maxLineLength: maxLineLength) else { return [] }
        return engine.extract(text: text, path: path, lines: lines)
    }

    private func engine(for language: SymbolLanguage) -> SymbolEngine? {
        if let engine = engines[language] { return engine }
        guard !failed.contains(language) else { return nil }
        do {
            let engine = try SymbolEngine(language)
            engines[language] = engine
            return engine
        } catch {
            failed.insert(language)
            return nil
        }
    }
}

/// Начала строк текста в UTF-16: перевод смещения в строку и колонку.
struct LineTable {
    private let starts: [Int]
    let count: Int

    /// `nil` — есть строка длиннее `maxLineLength`.
    init?(units: [UInt16], maxLineLength: Int) {
        var starts = [0]
        var previous = 0
        for (index, unit) in units.enumerated() where unit == 0x0A {
            if index - previous > maxLineLength { return nil }
            starts.append(index + 1)
            previous = index + 1
        }
        if units.count - previous > maxLineLength { return nil }
        self.starts = starts
        count = units.count
    }

    /// Строка с единицы и колонка с нуля.
    func position(of offset: Int) -> (line: Int, column: Int) {
        var low = 0, high = starts.count - 1
        while low < high {
            let middle = (low + high + 1) / 2
            if starts[middle] <= offset { low = middle } else { high = middle - 1 }
        }
        return (low + 1, offset - starts[low])
    }
}

/// Грамматика, парсер и скомпилированный запрос символов одного языка.
private final class SymbolEngine {
    let language: SymbolLanguage
    private let parser: Parser
    private let query: Query
    private let captureNames: [String]

    init(_ language: SymbolLanguage) throws {
        self.language = language
        let grammar = Language(language: language.syntax.grammar)
        parser = Parser()
        try parser.setLanguage(grammar)
        let query = try Query(language: grammar, data: Data(language.query.utf8))
        self.query = query
        captureNames = (0 ..< query.captureCount).map { query.captureName(for: $0) ?? "" }
    }

    private struct Hit {
        var node: Node
        var range: NSRange
        var pattern: Int
    }

    func extract(text: String, path: RepoPath, lines: LineTable) -> [SymbolOccurrence] {
        guard let tree = parser.parse(text), let root = tree.rootNode else { return [] }
        let string = NSString(string: text)
        let context = SwiftTreeSitter.Predicate.Context(textProvider: { range, _ in
            guard range.location >= 0, NSMaxRange(range) <= string.length else { return nil }
            return string.substring(with: range)
        })

        var globals: [(hit: Hit, role: SymbolRole, kind: SymbolKind)] = []
        var localDefs: [Hit] = []
        var localRefs: [Hit] = []
        let cursor = query.execute(in: tree)
        for match in cursor.resolve(with: context) {
            for capture in match.captures {
                guard capture.range.location != NSNotFound, captureNames.indices.contains(capture.index) else { continue }
                let name = captureNames[capture.index]
                if name.hasPrefix("_") { continue }
                let hit = Hit(node: capture.node, range: capture.range, pattern: capture.patternIndex)
                switch name {
                case "local.def": localDefs.append(hit)
                case "local.ref": localRefs.append(hit)
                default:
                    let parts = name.split(separator: ".", maxSplits: 1).map(String.init)
                    guard parts.count == 2, let kind = SymbolKind(rawValue: parts[1]) else { continue }
                    if parts[0] == "def" { globals.append((hit, .definition, kind)) }
                    else if parts[0] == "ref" { globals.append((hit, .reference, kind)) }
                }
            }
        }

        var result: [SymbolOccurrence] = []
        var taken: Set<Int> = []   // начала имён, уже занятые локальными переменными

        // Локальные переменные.
        if !language.scopeTypes.isEmpty {
            var defs: [NodeKey: [String: Int]] = [:]   // область → имя → смещение первого определения
            var scopes: [NodeKey: Node] = [:]
            for hit in localDefs.sorted(by: { $0.range.location < $1.range.location }) {
                guard let scope = enclosingScope(of: hit.node) else { continue }
                let key = NodeKey(scope)
                let name = string.substring(with: hit.range)
                scopes[key] = scope
                if defs[key]?[name] == nil {
                    defs[key, default: [:]][name] = hit.range.location
                    result.append(occurrence(name, .variable, .definition, hit.range, lines, path, node: hit.node,
                                             scope: scope, string: string))
                    taken.insert(hit.range.location)
                }
            }
            // Имя после `.`/`->` и метка аргумента — не локальная переменная, даже если имя совпало с параметром.
            let members = Set(globals.filter { $0.role == .reference && ($0.kind == .property || $0.kind == .method) }
                .map(\.hit.range.location))
            for hit in localRefs where !members.contains(hit.range.location)
                && hit.node.parent?.nodeType != "value_argument_label"
            {
                let name = string.substring(with: hit.range)
                var scope = enclosingScope(of: hit.node)
                while let current = scope {
                    let key = NodeKey(current)
                    if let defined = defs[key]?[name] {
                        if defined != hit.range.location, !taken.contains(hit.range.location) {
                            result.append(occurrence(name, .variable, .reference, hit.range, lines, path,
                                                     node: hit.node, scope: current, string: string))
                            taken.insert(hit.range.location)
                        }
                        break
                    }
                    scope = enclosingScope(of: current)
                }
            }
        }

        // Глобальные символы: на одном имени — определение, затем первый по порядку паттернов.
        var seen: Set<Int> = []
        for item in globals.sorted(by: {
            ($0.hit.range.location, $0.role == .definition ? 0 : 1, $0.hit.pattern)
                < ($1.hit.range.location, $1.role == .definition ? 0 : 1, $1.hit.pattern)
        }) {
            guard !taken.contains(item.hit.range.location) else { continue }
            guard seen.insert(item.hit.range.location).inserted else { continue }
            var kind = item.kind
            let name = string.substring(with: item.hit.range)
            if language.callWithCapitalIsClass, item.role == .reference, kind == .function,
                let first = name.unicodeScalars.first, first.properties.isUppercase
            {
                kind = .class
            }
            result.append(occurrence(name, kind, item.role, item.hit.range, lines, path, node: item.hit.node, scope: nil, string: string))
        }
        return result.sorted { ($0.line, $0.column) < ($1.line, $1.column) }
    }

    private func occurrence(
        _ name: String, _ kind: SymbolKind, _ role: SymbolRole, _ range: NSRange, _ lines: LineTable, _ path: RepoPath,
        node: Node, scope: Node?, string: NSString
    ) -> SymbolOccurrence {
        let position = lines.position(of: range.location)
        var scopeLines: ClosedRange<Int>?
        if let scope {
            let start = lines.position(of: scope.range.location).line
            let end = lines.position(of: max(scope.range.location, NSMaxRange(scope.range) - 1)).line
            scopeLines = start ... max(start, end)
        }
        return SymbolOccurrence(
            name: name, kind: kind, role: role, path: path, line: position.line, column: position.column,
            length: range.length, container: scope == nil ? container(of: node, name: range, string: string) : nil,
            scopeLines: scopeLines)
    }

    private func enclosingScope(of node: Node) -> Node? {
        var current = node.parent
        while let candidate = current {
            if let type = candidate.nodeType, language.scopeTypes.contains(type) { return candidate }
            current = candidate.parent
        }
        return nil
    }

    /// Имя ближайшего охватывающего контейнера (класс, trait, namespace…); сам объявляемый узел пропускается.
    private func container(of node: Node, name: NSRange, string: NSString) -> String? {
        var current = node.parent
        while let candidate = current {
            if let type = candidate.nodeType, let field = language.containerTypes[type],
                let nameNode = candidate.child(byFieldName: field), nameNode.range != name
            {
                let range = nameNode.range
                if range.location >= 0, NSMaxRange(range) <= string.length { return string.substring(with: range) }
            }
            current = candidate.parent
        }
        return nil
    }
}

private struct NodeKey: Hashable {
    let id: UInt
    init(_ node: Node) { id = node.id }
}
