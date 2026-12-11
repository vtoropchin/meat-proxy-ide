/// Выбранная строка попапа веток (как в списках JetBrains): одна подсветка, которую двигают
/// и стрелки, и курсор мыши. При открытии выбрана текущая ветка; стрелки идут по локальным,
/// затем remote-веткам, с концов списка — на другой конец.
public struct BranchSelection: Equatable, Sendable {
    /// `BranchEntry.id` выбранной ветки; `nil` — список пуст.
    public private(set) var selectedID: String?

    /// Выбор при открытии: текущая ветка, иначе первая.
    public init(in list: BranchList) {
        selectedID = Self.preferred(in: list)
    }

    /// Выбрать ветку (курсор мыши над строкой).
    public mutating func select(_ entry: BranchEntry) {
        selectedID = entry.id
    }

    /// Сдвинуть выбор на `offset` строк по кругу; без выбора — к первой (вниз) или последней (вверх).
    public mutating func move(by offset: Int, in list: BranchList) {
        let entries = list.entries
        guard !entries.isEmpty else {
            selectedID = nil
            return
        }
        guard let index = entries.firstIndex(where: { $0.id == selectedID }) else {
            selectedID = (offset < 0 ? entries.last : entries.first)?.id
            return
        }
        let count = entries.count
        selectedID = entries[((index + offset) % count + count) % count].id
    }

    /// После смены списка (фильтр, обновление ссылок): выбор остаётся, если ветка видна,
    /// иначе — текущая ветка, если видна, иначе первая.
    public mutating func reconcile(with list: BranchList) {
        if list.entries.contains(where: { $0.id == selectedID }) { return }
        selectedID = Self.preferred(in: list)
    }

    /// Выбранная ветка в `list`.
    public func selected(in list: BranchList) -> BranchEntry? {
        list.entries.first { $0.id == selectedID }
    }

    private static func preferred(in list: BranchList) -> String? {
        (list.local.first(where: \.isCurrent) ?? list.entries.first)?.id
    }
}

extension BranchList {
    /// Ветки в порядке показа: локальные, затем remote.
    public var entries: [BranchEntry] { local + remote }
}
