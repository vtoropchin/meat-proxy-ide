import Observation

/// Раскладка окна одного проекта: загружается из хранилища, согласуется с зарегистрированными
/// панелями и сохраняется после каждого изменения — так она переживает перезапуск.
///
/// Наблюдение — Observation: полосы инструментов и зоны окна перерисовываются по `layout`.
@MainActor
@Observable
public final class ProjectLayout {
    public let project: ProjectLocation
    /// ID панелей каждой зоны в порядке показа (из регистрации панелей).
    public let panels: [PanelZone: [PanelID]]
    public private(set) var layout: WindowLayout

    @ObservationIgnored private let store: any WindowLayoutStore

    public init(project: ProjectLocation, panels: [PanelZone: [PanelID]], store: any WindowLayoutStore) {
        self.project = project
        self.panels = panels
        self.store = store
        self.layout = (store.loadLayout(for: project) ?? .default).reconciled(with: panels)
    }

    /// Зона, в которой зарегистрирована панель; `nil` — панели нет.
    public func zone(of panel: PanelID) -> PanelZone? {
        PanelZone.allCases.first { panels[$0]?.contains(panel) == true }
    }

    /// Видна ли панель сейчас (её зона видна и панель в ней активна).
    public func isShowing(_ panel: PanelID) -> Bool {
        guard let zone = zone(of: panel) else { return false }
        return layout[zone].isVisible && layout[zone].activePanel == panel
    }

    public func toggleZone(_ zone: PanelZone) {
        // Пустую зону не показываем: в ней нечего открыть.
        guard panels[zone]?.isEmpty == false else { return }
        update { $0.toggleZone(zone) }
    }

    /// Кнопка панели: открыть панель либо спрятать её зону, если панель уже открыта.
    public func togglePanel(_ panel: PanelID) {
        guard let zone = zone(of: panel) else { return }
        update { $0.togglePanel(panel, in: zone) }
    }

    /// Открыть панель и показать её зону. Неизвестная панель игнорируется.
    public func showPanel(_ panel: PanelID) {
        guard let zone = zone(of: panel) else { return }
        update { $0.showPanel(panel, in: zone) }
    }

    /// Пользователь растянул зону. Размер скрытой зоны не меняется.
    public func resize(_ zone: PanelZone, to size: Double) {
        guard layout[zone].isVisible else { return }
        update { $0.resize(zone, to: size) }
    }

    private func update(_ change: (inout WindowLayout) -> Void) {
        var next = layout
        change(&next)
        guard next != layout else { return }
        layout = next
        store.saveLayout(next, for: project)
    }
}
