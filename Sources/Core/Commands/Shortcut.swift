/// Клавиша-модификатор. Порядок `allCases` — порядок показа в macOS: ⌃⌥⇧⌘.
public enum ModifierKey: String, CaseIterable, Codable, Sendable {
    case control
    case option
    case shift
    case command

    public var symbol: String {
        switch self {
        case .control: "⌃"
        case .option: "⌥"
        case .shift: "⇧"
        case .command: "⌘"
        }
    }
}

/// Набор модификаторов сочетания.
public struct KeyModifiers: OptionSet, Hashable, Codable, Sendable {
    public let rawValue: Int

    public init(rawValue: Int) {
        self.rawValue = rawValue
    }

    public static let control = KeyModifiers(rawValue: 1 << 0)
    public static let option = KeyModifiers(rawValue: 1 << 1)
    public static let shift = KeyModifiers(rawValue: 1 << 2)
    public static let command = KeyModifiers(rawValue: 1 << 3)

    public init(_ key: ModifierKey) {
        switch key {
        case .control: self = .control
        case .option: self = .option
        case .shift: self = .shift
        case .command: self = .command
        }
    }

    /// Модификаторы в порядке показа macOS.
    public var keys: [ModifierKey] {
        ModifierKey.allCases.filter { contains(KeyModifiers($0)) }
    }
}

/// Основная клавиша сочетания.
public enum Key: Hashable, Codable, Sendable, ExpressibleByStringLiteral {
    /// Печатный символ; буквы хранятся в нижнем регистре (⇧ задаётся модификатором).
    case character(String)
    /// Функциональная клавиша F1…F20.
    case function(Int)
    case escape
    case enter
    case tab
    case delete
    case space
    case left
    case right
    case up
    case down

    public init(stringLiteral value: String) {
        self = .character(value.lowercased())
    }

    /// Клавиша, которую можно назначить: один видимый символ (пробел, Tab, Return — отдельные
    /// случаи, иначе одно сочетание имело бы два значения), F1…F20.
    public var isValid: Bool {
        switch self {
        case .character(let text):
            text.count == 1 && text.unicodeScalars.allSatisfy { !$0.properties.isWhitespace && $0.properties.generalCategory != .control }
        case .function(let number): (1...20).contains(number)
        default: true
        }
    }

    public var displayText: String {
        switch self {
        case .character(let text): text.uppercased()
        case .function(let number): "F\(number)"
        case .escape: "⎋"
        case .enter: "↩"
        case .tab: "⇥"
        case .delete: "⌫"
        case .space: "Space"
        case .left: "←"
        case .right: "→"
        case .up: "↑"
        case .down: "↓"
        }
    }

    fileprivate var normalized: Key {
        if case .character(let text) = self { return .character(text.lowercased()) }
        return self
    }
}

/// Нажатие: основная клавиша с модификаторами.
public struct KeyStroke: Hashable, Codable, Sendable {
    public let key: Key
    public let modifiers: KeyModifiers

    public init(key: Key, modifiers: KeyModifiers) {
        self.key = key.normalized
        self.modifiers = modifiers
    }

    public var displayText: String {
        modifiers.keys.map(\.symbol).joined() + key.displayText
    }
}

/// Сочетание клавиш команды. Кроме обычного нажатия JetBrains использует двойное нажатие
/// модификатора (⇧⇧ — Search Everywhere); меню macOS его не умеет, его ловит монитор клавиш.
public enum Shortcut: Hashable, Codable, Sendable {
    case stroke(KeyStroke)
    case doubleTap(ModifierKey)

    public static func stroke(_ key: Key, _ modifiers: KeyModifiers) -> Shortcut {
        .stroke(KeyStroke(key: key, modifiers: modifiers))
    }

    public var isValid: Bool {
        switch self {
        case .stroke(let stroke): stroke.key.isValid
        case .doubleTap: true
        }
    }

    /// Текст для меню и подсказок: «⇧⌘K», «⌥F12», «⇧⇧».
    public var displayText: String {
        switch self {
        case .stroke(let stroke): stroke.displayText
        case .doubleTap(let key): key.symbol + key.symbol
        }
    }
}
