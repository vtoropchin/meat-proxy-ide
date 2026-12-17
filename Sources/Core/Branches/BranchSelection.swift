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
/// (папкам и веткам) всех секций без перехода по кругу, ←/→ — по `TreeArrowNavigation`.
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

    /// Сдвинуть выбор на `offset` строк, не дальше краёв списка; без выбора — к первой (вниз) или последней (вверх).
    public mutating func move(by offset: Int, in rows: [BranchTreeRow]) {
        guard !rows.isEmpty else {
            selectedID = nil
            return
        }
        guard let index = rows.firstIndex(where: { $0.id == selectedID }) else {
            selectedID = (offset < 0 ? rows.last : rows.first)?.id
            return
        }
        selectedID = rows[min(max(index + offset, 0), rows.count - 1)].id
    }

    /// ← / → по общему правилу деревьев (`TreeArrowNavigation`): переход выделения делает сам,
    /// раскрытие и сворачивание папки возвращает вызывающему.
    public mutating func arrow(_ direction: TreeArrowDirection, in rows: [BranchTreeRow]) -> BranchFolderChange? {
        guard let index = rows.firstIndex(where: { $0.id == selectedID }) else { return nil }
        let row = rows[index]
        let next = index + 1 < rows.count ? rows[index + 1] : nil
        switch TreeArrowNavigation.action(
            for: direction, isDirectory: row.isFolder, isExpanded: row.isExpanded,
            hasChildren: next?.parentID == row.id, hasParent: row.parentID != nil)
        {
        case .expand: return BranchFolderChange(id: row.id, expanded: true)
        case .collapse: return BranchFolderChange(id: row.id, expanded: false)
        case .selectFirstChild, .selectNext: selectedID = next?.id ?? selectedID
        case .selectParent: selectedID = row.parentID
        case .nothing: break
        }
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
