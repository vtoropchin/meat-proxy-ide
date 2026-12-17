/// Смена раскрытия папки веток, которую просит стрелка.
public struct BranchFolderChange: Equatable, Sendable {
    public let id: String
    public let expanded: Bool

    public init(id: String, expanded: Bool) {
        self.id = id
        self.expanded = expanded
    }
}

/// Выбранная строка попапа веток (как в списках JetBrains): одна подсветка, которую двигают
/// и стрелки, и курсор мыши. При открытии выбрана текущая ветка; ↑/↓ идут по видимым строкам
/// (папкам и веткам) всех секций, с концов списка — на другой конец.
public struct BranchSelection: Equatable, Sendable {
    /// `BranchTreeRow.id` выбранной строки; `nil` — список пуст.
    public private(set) var selectedID: String?

    /// Выбор при открытии: текущая ветка, иначе первая по имени видимая ветка, иначе первая строка.
    public init(in rows: [BranchTreeRow]) {
        selectedID = Self.preferred(in: rows)
    }

    /// Выбрать строку (курсор мыши над ней).
    public mutating func select(id: String) {
        selectedID = id
    }

    /// Сдвинуть выбор на `offset` строк по кругу; без выбора — к первой (вниз) или последней (вверх).
    public mutating func move(by offset: Int, in rows: [BranchTreeRow]) {
        guard !rows.isEmpty else {
            selectedID = nil
            return
        }
        guard let index = rows.firstIndex(where: { $0.id == selectedID }) else {
            selectedID = (offset < 0 ? rows.last : rows.first)?.id
            return
        }
        let count = rows.count
        selectedID = rows[((index + offset) % count + count) % count].id
    }

    /// →: свёрнутая папка просит развернуться; у остальных строк ничего.
    public func arrowRight(in rows: [BranchTreeRow]) -> BranchFolderChange? {
        guard let row = selected(in: rows), row.isFolder, !row.isExpanded else { return nil }
        return BranchFolderChange(id: row.id, expanded: true)
    }

    /// ←: развёрнутая папка просит свернуться; с ветки и свёрнутой папки выбор переходит
    /// к родительской папке, если она есть.
    public mutating func arrowLeft(in rows: [BranchTreeRow]) -> BranchFolderChange? {
        guard let row = selected(in: rows) else { return nil }
        if row.isExpanded { return BranchFolderChange(id: row.id, expanded: false) }
        if let parent = row.parentID { selectedID = parent }
        return nil
    }

    /// После смены списка (фильтр, раскрытие, обновление ссылок): выбор остаётся, если строка видна,
    /// иначе — как при открытии. `preferringBranch` — идёт поиск: с папки выбор уходит на ветку,
    /// чтобы Enter открыл меню найденной ветки.
    public mutating func reconcile(with rows: [BranchTreeRow], preferringBranch: Bool = false) {
        if let row = selected(in: rows), !(preferringBranch && row.isFolder) { return }
        selectedID = Self.preferred(in: rows)
    }

    /// Выбранная строка в `rows`.
    public func selected(in rows: [BranchTreeRow]) -> BranchTreeRow? {
        rows.first { $0.id == selectedID }
    }

    private static func preferred(in rows: [BranchTreeRow]) -> String? {
        // Не первая по показу (папки идут раньше веток), а первая по имени: текущая, локальные, remote.
        func precedes(_ lhs: BranchEntry, _ rhs: BranchEntry) -> Bool {
            if lhs.isCurrent != rhs.isCurrent { return lhs.isCurrent }
            if lhs.isRemote != rhs.isRemote { return !lhs.isRemote }
            return lhs.name.branchOrderLess(rhs.name)
        }
        return rows.compactMap(\.entry).min(by: precedes)?.id ?? rows.first?.id
    }
}
