/// Переход из диффа в файл рабочего дерева (Jump to Source, F4): какая строка файла
/// соответствует месту в диффе. Чистые функции, без UI.
public enum DiffSourceJump {
    /// Строка диффа, от которой считается переход: строка последнего щелчка мышью, иначе первая
    /// строка текущего блока изменений (после F7), иначе верхняя видимая строка. Результат
    /// прижат к границам документа; пустой документ — 0.
    public static func anchorRow(
        clickedRow: Int?, currentChange: Int?, topVisibleRow: Int, in document: DiffDocument, layout: DiffLayout
    ) -> Int {
        let count = document.rowCount(in: layout)
        guard count > 0 else { return 0 }
        let row: Int
        if let clickedRow {
            row = clickedRow
        } else if let currentChange, document.blocks.indices.contains(currentChange) {
            row = document.rows(of: currentChange, in: layout).lowerBound
        } else {
            row = topVisibleRow
        }
        return min(max(row, 0), count - 1)
    }

    /// Номер строки новой (правой) стороны для строки диффа. У строки без новой стороны
    /// (удалённая, заполнитель, пропуск) — ближайшая следующая строка с новым номером, иначе
    /// ближайшая предыдущая, иначе 1 (в диффе нет строк новой стороны).
    public static func line(forRow row: Int, in document: DiffDocument, layout: DiffLayout) -> Int {
        let numbers: [Int?]
        switch layout {
        case .sideBySide: numbers = document.sideBySide.map { $0.right?.number }
        case .unified: numbers = document.unified.map(\.newNumber)
        }
        guard !numbers.isEmpty else { return 1 }
        let start = min(max(row, 0), numbers.count - 1)
        if let number = numbers[start] { return number }
        if let next = numbers[start...].lazy.compactMap({ $0 }).first { return next }
        if let previous = numbers[..<start].reversed().lazy.compactMap({ $0 }).first { return previous }
        return 1
    }
}
