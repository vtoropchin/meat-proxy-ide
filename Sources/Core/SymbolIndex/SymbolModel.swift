/// Вид символа. Определения и использования одного имени сопоставляются по виду
/// (`SymbolKind.canResolve`): тип не разрешается, только имя и вид.
public enum SymbolKind: String, CaseIterable, Hashable, Sendable {
    case `class`, interface, trait, `enum`, function, method, property, constant, variable, namespace, type

    /// Виды определений, на которые может указывать использование этого вида.
    /// Теги грамматик часто не отличают вызов функции от вызова метода, класс от типа — поэтому
    /// наборы шире одного вида.
    public var declarationKinds: Set<SymbolKind> {
        switch self {
        case .function, .method: [.function, .method]
        case .class, .interface, .trait, .enum, .type: [.class, .interface, .trait, .enum, .type]
        case .property, .constant: [.property, .constant]
        case .variable: [.variable]
        case .namespace: [.namespace]
        }
    }

    /// Виды использований, которые могут указывать на определение этого вида (обратное к `declarationKinds`).
    public var usageKinds: Set<SymbolKind> {
        Set(SymbolKind.allCases.filter { $0.declarationKinds.contains(self) })
    }

    /// Может ли использование вида `reference` указывать на определение вида `definition`.
    public static func canResolve(reference: SymbolKind, definition: SymbolKind) -> Bool {
        reference.declarationKinds.contains(definition)
    }
}

public enum SymbolRole: String, Hashable, Sendable {
    case definition, reference
}

/// Вхождение символа в файл: определение или использование.
public struct SymbolOccurrence: Hashable, Sendable {
    public var name: String
    public var kind: SymbolKind
    public var role: SymbolRole
    public var path: RepoPath
    /// Строка с единицы.
    public var line: Int
    /// Колонка с нуля, в единицах UTF-16 от начала строки.
    public var column: Int
    /// Длина имени в единицах UTF-16.
    public var length: Int
    /// Имя охватывающего типа/пространства имён (для сортировки и показа), если есть.
    public var container: String?
    /// Для локальных переменных (`kind == .variable`): строки охватывающей функции (включительно).
    /// Такое вхождение видно только внутри этого диапазона своего файла. `nil` — не локальное.
    public var scopeLines: ClosedRange<Int>?

    public init(
        name: String, kind: SymbolKind, role: SymbolRole, path: RepoPath, line: Int, column: Int, length: Int? = nil,
        container: String? = nil, scopeLines: ClosedRange<Int>? = nil
    ) {
        self.name = name
        self.kind = kind
        self.role = role
        self.path = path
        self.line = line
        self.column = column
        self.length = length ?? name.utf16.count
        self.container = container
        self.scopeLines = scopeLines
    }

    /// Положение для перехода в редакторе (колонка с единицы).
    public var position: TextPosition { TextPosition(line: line, column: column + 1) }

    public var isLocal: Bool { scopeLines != nil }
}

/// Отпечаток файла для сверки индекса с диском.
public struct SourceFingerprint: Hashable, Sendable {
    /// Время изменения: секунды с 1970 (с долями).
    public var modified: Double
    public var size: Int

    public init(modified: Double, size: Int) {
        self.modified = modified
        self.size = size
    }
}

/// Состояние индексации для статус-бара.
public enum SymbolIndexState: Equatable, Sendable {
    /// Не запущен или остановлен.
    case idle
    /// Идёт индексация: обработано `done` из `total` файлов.
    case indexing(done: Int, total: Int)
    /// Индекс актуален.
    case ready
    case failed(String)

    public var isIndexing: Bool {
        if case .indexing = self { true } else { false }
    }
}

/// Результат индексации одного файла для записи в хранилище.
public struct SymbolFileUpdate: Equatable, Sendable {
    public var path: RepoPath
    public var fingerprint: SourceFingerprint
    /// Пусто — файл просмотрен, символов нет (запись нужна, чтобы не разбирать его снова).
    public var occurrences: [SymbolOccurrence]

    public init(path: RepoPath, fingerprint: SourceFingerprint, occurrences: [SymbolOccurrence]) {
        self.path = path
        self.fingerprint = fingerprint
        self.occurrences = occurrences
    }
}
