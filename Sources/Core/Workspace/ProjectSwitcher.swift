import Foundation

/// Попап проектов в заголовке окна: строки действий и проектов, поиск и одна выбранная строка,
/// которую двигают и ↑/↓, и курсор мыши. При открытии выбран текущий проект.
public struct ProjectSwitcher: Equatable, Sendable {
    public enum Action: String, CaseIterable, Sendable {
        case open, clone

        public var title: String {
            switch self {
            case .open: String(localized: "Open…", table: "Core", comment: "Project switcher action")
            case .clone: String(localized: "Clone Repository…", table: "Core", comment: "Project switcher action")
            }
        }
    }

    public enum Row: Equatable, Identifiable, Sendable {
        case action(Action)
        case project(ProjectMenu.Item, in: ProjectMenu.Section.Kind)

        public var id: String {
            switch self {
            case .action(let action): "action:" + action.rawValue
            case .project(let item, _): "project:" + item.project.path
            }
        }
    }

    private let allSections: [ProjectMenu.Section]
    /// `Row.id` выбранной строки; `nil` — по запросу ничего не найдено.
    public private(set) var selectedID: String?

    /// Текст поиска: отбирает проекты по имени и пути без учёта регистра. Действия видны всегда.
    public var filter = "" {
        didSet {
            if filter != oldValue { reconcile() }
        }
    }

    public init(sections: [ProjectMenu.Section]) {
        allSections = sections
        selectedID = initialID
    }

    /// Секции с проектами, подходящими под поиск; секция без строк не входит.
    public var sections: [ProjectMenu.Section] {
        let needle = needle
        guard !needle.isEmpty else { return allSections }
        return allSections.compactMap { section in
            let items = section.items.filter { item in
                [item.name, item.project.path, item.displayPath].contains { $0.lowercased().contains(needle) }
            }
            return items.isEmpty ? nil : ProjectMenu.Section(kind: section.kind, items: items)
        }
    }

    public var actionRows: [Row] {
        Action.allCases.map(Row.action)
    }

    /// Все выбираемые строки в порядке показа.
    public var rows: [Row] {
        actionRows + projectRows
    }

    public var selected: Row? {
        rows.first { $0.id == selectedID }
    }

    /// Выбрать видимую строку (курсор мыши над ней, щелчок).
    public mutating func select(id: String) {
        if rows.contains(where: { $0.id == id }) { selectedID = id }
    }

    /// Сдвинуть выбор на `offset` строк, на концах списка — остановиться;
    /// без выбора — к первой строке (вниз) или последней (вверх).
    public mutating func move(by offset: Int) {
        let rows = rows
        guard let index = rows.firstIndex(where: { $0.id == selectedID }) else {
            selectedID = (offset < 0 ? rows.last : rows.first)?.id
            return
        }
        selectedID = rows[min(max(index + offset, 0), rows.count - 1)].id
    }

    private var needle: String {
        BranchList.needle(filter)
    }

    private var projectRows: [Row] {
        sections.flatMap { section in section.items.map { Row.project($0, in: section.kind) } }
    }

    private var initialID: String? {
        let projects = projectRows
        let current = projects.first { row in
            if case .project(let item, _) = row { item.isCurrent } else { false }
        }
        return (current ?? projects.first ?? rows.first)?.id
    }

    /// После смены поиска. Идёт поиск — выбор остаётся на видимом проекте или уходит на первый
    /// найденный (без совпадений — пропадает: Enter не должен открыть «Open…»). Поиск очищен —
    /// выбор остаётся, а без него возвращается как при открытии.
    private mutating func reconcile() {
        guard !needle.isEmpty else {
            if selected == nil { selectedID = initialID }
            return
        }
        let projects = projectRows
        if projects.contains(where: { $0.id == selectedID }) { return }
        selectedID = projects.first?.id
    }
}
