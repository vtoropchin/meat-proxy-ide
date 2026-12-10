/// Одна правка между двумя версиями текста в единицах UTF-16: общий префикс и общий суффикс
/// сохраняются, середина заменена. Нужна для инкрементального разбора: порт подсветки
/// получает текст целиком, правку восстанавливаем сравнением с прошлой версией.
struct TextEdit: Equatable, Sendable {
    var start: Int
    var oldEnd: Int
    var newEnd: Int

    /// Позиция (строка, столбец в UTF-16) по смещению — как у `Point` tree-sitter, но в
    /// единицах UTF-16; в байты переводит вызывающий.
    struct Position: Equatable, Sendable {
        var row: Int
        var column: Int
    }

    /// `nil` — тексты совпадают.
    init?(old: [UInt16], new: [UInt16]) {
        let limit = min(old.count, new.count)
        var prefix = 0
        while prefix < limit, old[prefix] == new[prefix] { prefix += 1 }
        if prefix == old.count, prefix == new.count { return nil }
        var suffix = 0
        while suffix < limit - prefix, old[old.count - 1 - suffix] == new[new.count - 1 - suffix] { suffix += 1 }
        // Не разрываем суррогатную пару: tree-sitter читает UTF-16 по кодовым точкам.
        var start = prefix
        if start > 0, Self.isLowSurrogate(new.indices.contains(start) ? new[start] : nil)
            || Self.isLowSurrogate(old.indices.contains(start) ? old[start] : nil)
        {
            start -= 1
        }
        var oldEnd = old.count - suffix
        var newEnd = new.count - suffix
        if suffix > 0, Self.isLowSurrogate(old.indices.contains(oldEnd) ? old[oldEnd] : nil) {
            oldEnd += 1
            newEnd += 1
        }
        self.start = start
        self.oldEnd = max(oldEnd, start)
        self.newEnd = max(newEnd, start)
    }

    init(start: Int, oldEnd: Int, newEnd: Int) {
        self.start = start
        self.oldEnd = oldEnd
        self.newEnd = newEnd
    }

    /// Строка и столбец смещения `offset` в тексте.
    static func position(of offset: Int, in text: [UInt16]) -> Position {
        var row = 0
        var lineStart = 0
        var index = 0
        let end = min(offset, text.count)
        while index < end {
            if text[index] == 0x0A {
                row += 1
                lineStart = index + 1
            }
            index += 1
        }
        return Position(row: row, column: end - lineStart)
    }

    private static func isLowSurrogate(_ unit: UInt16?) -> Bool {
        guard let unit else { return false }
        return unit >= 0xDC00 && unit <= 0xDFFF
    }
}
