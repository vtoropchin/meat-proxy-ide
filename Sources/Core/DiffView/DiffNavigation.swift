/// Навигация по изменениям (F7 / ⇧F7): следующий и предыдущий блок относительно текущей
/// позиции. Позиция — текущий блок, а если его нет — верхняя видимая строка.
public enum DiffNavigation {
    /// Следующий блок после текущего; без текущего — первый блок, начинающийся ниже `row`.
    /// На последнем блоке — `nil` (по кругу не переходим).
    public static func next(
        after current: Int?, row: Int, in document: DiffDocument, layout: DiffLayout
    ) -> Int? {
        guard !document.blocks.isEmpty else { return nil }
        if let current {
            return current + 1 < document.blocks.count ? current + 1 : nil
        }
        return document.blocks.indices.first { document.rows(of: $0, in: layout).lowerBound >= row }
    }

    /// Предыдущий блок перед текущим; без текущего — последний блок, начинающийся выше `row`.
    public static func previous(
        before current: Int?, row: Int, in document: DiffDocument, layout: DiffLayout
    ) -> Int? {
        guard !document.blocks.isEmpty else { return nil }
        if let current {
            return current > 0 ? current - 1 : nil
        }
        return document.blocks.indices.last { document.rows(of: $0, in: layout).lowerBound < row }
    }
}
