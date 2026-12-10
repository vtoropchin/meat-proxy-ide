/// Фиксированная зона окна проекта для панелей (tool windows). Центр окна — редактор, он не зона.
/// Без docking/undock: панель живёт в той зоне, которую ей задала регистрация.
public enum PanelZone: String, CaseIterable, Codable, Sendable {
    case left
    case bottom
    case right
}

/// Устойчивый идентификатор панели: ключ регистрации и сохранённой раскладки.
/// Меняется только с миграцией сохранённых раскладок — иначе выбор панели теряется.
public struct PanelID: RawRepresentable, Hashable, Codable, Sendable, ExpressibleByStringLiteral,
    CustomStringConvertible
{
    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    public init(stringLiteral value: String) {
        self.rawValue = value
    }

    public var description: String { rawValue }

    // Стандартные панели MVP. Новая панель может объявить свой ID рядом со своим кодом.
    public static let project: PanelID = "project"
    public static let commit: PanelID = "commit"
    public static let terminal: PanelID = "terminal"
    public static let gitLog: PanelID = "gitLog"
    public static let find: PanelID = "find"
}

/// Пределы размера зоны в точках: ширина для боковых зон, высота для нижней.
public struct ZoneSizeLimits: Equatable, Sendable {
    public let minimum: Double
    public let maximum: Double

    public init(minimum: Double, maximum: Double) {
        precondition(minimum > 0 && minimum <= maximum, "Invalid zone size limits")
        self.minimum = minimum
        self.maximum = maximum
    }

    public func clamp(_ size: Double) -> Double {
        guard size.isFinite else { return minimum }
        return min(max(size, minimum), maximum)
    }

    public static func `for`(_ zone: PanelZone) -> ZoneSizeLimits {
        switch zone {
        case .left, .right: ZoneSizeLimits(minimum: 160, maximum: 900)
        case .bottom: ZoneSizeLimits(minimum: 100, maximum: 900)
        }
    }
}

/// Состояние одной зоны: видна ли, её размер и какая панель в ней открыта.
public struct ZoneState: Equatable, Codable, Sendable {
    public var isVisible: Bool
    public var size: Double
    /// Открытая панель зоны; `nil` — зона пуста.
    public var activePanel: PanelID?

    public init(isVisible: Bool, size: Double, activePanel: PanelID? = nil) {
        self.isVisible = isVisible
        self.size = size
        self.activePanel = activePanel
    }

}

/// Сохранённая зона с необязательными полями: раскладка старой версии без какого-то поля
/// дополняется значением по умолчанию, а не становится нечитаемой целиком.
private struct StoredZoneState: Decodable {
    var isVisible: Bool?
    var size: Double?
    var activePanel: PanelID?

    func merged(over fallback: ZoneState) -> ZoneState {
        ZoneState(
            isVisible: isVisible ?? fallback.isVisible, size: size ?? fallback.size,
            activePanel: activePanel ?? fallback.activePanel)
    }
}

/// Раскладка окна проекта: состояние каждой зоны. Значение; правила изменения — здесь же,
/// хранение — через порт `WindowLayoutStore`.
public struct WindowLayout: Equatable, Codable, Sendable {
    public var left: ZoneState
    public var bottom: ZoneState
    public var right: ZoneState

    public init(left: ZoneState, bottom: ZoneState, right: ZoneState) {
        self.left = left
        self.bottom = bottom
        self.right = right
    }

    /// Раскладка нового проекта: слева Project, снизу Terminal, правая зона скрыта.
    public static let `default` = WindowLayout(
        left: ZoneState(isVisible: true, size: 280, activePanel: .project),
        bottom: ZoneState(isVisible: true, size: 240, activePanel: .terminal),
        right: ZoneState(isVisible: false, size: 280, activePanel: nil)
    )

    private enum CodingKeys: String, CodingKey {
        case left, bottom, right
    }

    /// Устойчивое чтение: отсутствующие зоны и поля берутся из раскладки по умолчанию.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        func zone(_ key: CodingKeys, _ fallback: ZoneState) throws -> ZoneState {
            try container.decodeIfPresent(StoredZoneState.self, forKey: key)?.merged(over: fallback) ?? fallback
        }
        let defaults = WindowLayout.default
        left = try zone(.left, defaults.left)
        bottom = try zone(.bottom, defaults.bottom)
        right = try zone(.right, defaults.right)
    }

    public subscript(zone: PanelZone) -> ZoneState {
        get {
            switch zone {
            case .left: left
            case .bottom: bottom
            case .right: right
            }
        }
        set {
            switch zone {
            case .left: left = newValue
            case .bottom: bottom = newValue
            case .right: right = newValue
            }
        }
    }

    /// Показать или скрыть зону целиком (выбор панели сохраняется).
    public mutating func toggleZone(_ zone: PanelZone) {
        self[zone].isVisible.toggle()
    }

    /// Поведение кнопки панели на полосе инструментов JetBrains: открытая видимая панель
    /// прячет зону, иначе панель становится активной и зона показывается.
    public mutating func togglePanel(_ panel: PanelID, in zone: PanelZone) {
        if self[zone].isVisible, self[zone].activePanel == panel {
            self[zone].isVisible = false
        } else {
            showPanel(panel, in: zone)
        }
    }

    /// Открыть панель и показать её зону (команда «перейти к панели»).
    public mutating func showPanel(_ panel: PanelID, in zone: PanelZone) {
        self[zone].activePanel = panel
        self[zone].isVisible = true
    }

    /// Новый размер зоны в её пределах.
    public mutating func resize(_ zone: PanelZone, to size: Double) {
        self[zone].size = ZoneSizeLimits.for(zone).clamp(size)
    }

    /// Раскладка, согласованная с зарегистрированными панелями: активная панель зоны —
    /// одна из её панелей (иначе первая), зона без панелей скрыта, размеры в пределах.
    /// `panels` — ID панелей каждой зоны в порядке показа.
    public func reconciled(with panels: [PanelZone: [PanelID]]) -> WindowLayout {
        var result = self
        for zone in PanelZone.allCases {
            let available = panels[zone] ?? []
            var state = result[zone]
            state.size = ZoneSizeLimits.for(zone).clamp(state.size)
            if let active = state.activePanel, available.contains(active) {
                // Выбор действителен.
            } else {
                state.activePanel = available.first
            }
            if available.isEmpty {
                state.isVisible = false
            }
            result[zone] = state
        }
        return result
    }
}

/// Хранилище раскладки окна для каждого проекта между запусками. Реализация — в Main.
@MainActor
public protocol WindowLayoutStore: AnyObject {
    /// Сохранённая раскладка проекта; `nil` — сохранённой нет или она не читается.
    func loadLayout(for project: ProjectLocation) -> WindowLayout?
    func saveLayout(_ layout: WindowLayout, for project: ProjectLocation)
}
