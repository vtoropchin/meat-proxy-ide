import Foundation

/// Идентификатор вкладки терминала: уникален в пределах окна, не переиспользуется.
public struct TerminalTabID: Hashable, Sendable {
    public let rawValue: Int
}

/// Вкладка встроенного терминала.
public struct TerminalTab: Equatable, Sendable, Identifiable {
    public let id: TerminalTabID
    /// «Local», «Local (2)», … — как во встроенном терминале JetBrains.
    public let title: String
}

/// Вкладки терминала одного окна проекта: порядок, выбор, имена.
///
/// Живут, пока открыто окно; оболочки вкладок принадлежат представлению, модель хранит только
/// правила: новая вкладка встаёт в конец и выбирается; после закрытия выбранной выбирается
/// соседняя справа, иначе слева.
public struct TerminalTabs: Equatable, Sendable {
    public private(set) var tabs: [TerminalTab] = []
    public private(set) var selectedID: TerminalTabID?
    private var nextID = 1

    public init() {}

    public var isEmpty: Bool { tabs.isEmpty }

    public var selected: TerminalTab? {
        selectedID.flatMap { id in tabs.first { $0.id == id } }
    }

    /// Новая вкладка в конце списка; становится выбранной.
    @discardableResult
    public mutating func open() -> TerminalTabID {
        let id = TerminalTabID(rawValue: nextID)
        nextID += 1
        tabs.append(TerminalTab(id: id, title: Self.title(number: freeNumber())))
        selectedID = id
        return id
    }

    /// Выбрать вкладку; неизвестный ID игнорируется.
    public mutating func select(_ id: TerminalTabID) {
        guard tabs.contains(where: { $0.id == id }) else { return }
        selectedID = id
    }

    /// Закрыть вкладку; неизвестный ID игнорируется.
    public mutating func close(_ id: TerminalTabID) {
        guard let index = tabs.firstIndex(where: { $0.id == id }) else { return }
        tabs.remove(at: index)
        guard selectedID == id else { return }
        if tabs.isEmpty {
            selectedID = nil
        } else {
            selectedID = tabs[min(index, tabs.count - 1)].id
        }
    }

    /// Наименьший номер, которого нет среди открытых вкладок (1 — «Local» без номера).
    private func freeNumber() -> Int {
        let used = Set(tabs.map(\.title))
        var number = 1
        while used.contains(Self.title(number: number)) { number += 1 }
        return number
    }

    private static func title(number: Int) -> String {
        number == 1
            ? String(localized: "Local terminal tab", defaultValue: "Local", table: "Core", comment: "Name of the first terminal tab")
            : String(localized: "Local (\(number))", table: "Core", comment: "Name of the n-th terminal tab; %lld is the tab number")
    }
}
