/// Слово под курсором: буквы, цифры и `_`. Знак `$` переменной PHP в слово не входит:
/// извлекатели сообщают имена переменных без `$`.
public struct SymbolWord: Equatable, Sendable {
    public var name: String
    /// Строка с единицы и колонка с нуля (UTF-16) начала слова.
    public var line: Int
    public var column: Int

    public init(name: String, line: Int, column: Int) {
        self.name = name
        self.line = line
        self.column = column
    }
}

public enum SymbolAtPosition {
    /// Слово под курсором или сразу перед ним. `offset` — UTF-16 от начала `text`.
    /// Нет слова — `nil`.
    public static func word(in text: String, utf16Offset offset: Int) -> SymbolWord? {
        let units = Array(text.utf16)
        guard offset >= 0, offset <= units.count else { return nil }
        var start = offset
        var end = offset
        if !(offset < units.count && isWord(units[offset])) {
            // Курсор сразу после слова: берём слово слева.
            guard offset > 0, isWord(units[offset - 1]) else { return nil }
        }
        while start > 0, isWord(units[start - 1]) { start -= 1 }
        while end < units.count, isWord(units[end]) { end += 1 }
        guard start < end, !isDigit(units[start]) else { return nil }
        let name = String(decoding: units[start ..< end], as: UTF16.self)
        var line = 1
        var lineStart = 0
        for index in 0 ..< start where units[index] == 0x0A {
            line += 1
            lineStart = index + 1
        }
        return SymbolWord(name: name, line: line, column: start - lineStart)
    }

    private static func isDigit(_ unit: UInt16) -> Bool { unit >= 0x30 && unit <= 0x39 }

    private static func isWord(_ unit: UInt16) -> Bool {
        if isDigit(unit) || unit == 0x5F { return true }
        if (unit >= 0x41 && unit <= 0x5A) || (unit >= 0x61 && unit <= 0x7A) { return true }
        return unit > 0x7F && unit != 0x2028 && unit != 0x2029 && unit != 0xA0
    }
}
