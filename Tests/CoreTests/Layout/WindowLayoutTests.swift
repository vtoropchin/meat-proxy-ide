import Core
import Foundation
import Testing

@Suite struct WindowLayoutTests {
    private let standard: [PanelZone: [PanelID]] = [
        .left: [.project, .commit],
        .bottom: [.terminal, .gitLog, .find],
    ]

    @Test func defaultLayoutShowsProjectAndTerminalAndHidesRightZone() {
        let layout = WindowLayout.default.reconciled(with: standard)
        #expect(layout.left == ZoneState(isVisible: true, size: 280, activePanel: .project))
        #expect(layout.bottom == ZoneState(isVisible: true, size: 240, activePanel: .terminal))
        #expect(layout.right.isVisible == false)
        #expect(layout.right.activePanel == nil)
    }

    @Test func togglePanelSwitchesActivePanelThenHidesZone() {
        var layout = WindowLayout.default
        layout.togglePanel(.commit, in: .left)
        #expect(layout.left.activePanel == .commit)
        #expect(layout.left.isVisible)

        layout.togglePanel(.commit, in: .left)
        #expect(layout.left.isVisible == false)
        #expect(layout.left.activePanel == .commit)

        layout.togglePanel(.commit, in: .left)
        #expect(layout.left.isVisible)
    }

    @Test func showPanelAlwaysShowsZone() {
        var layout = WindowLayout.default
        layout.bottom.isVisible = false
        layout.showPanel(.find, in: .bottom)
        layout.showPanel(.find, in: .bottom)
        #expect(layout.bottom == ZoneState(isVisible: true, size: 240, activePanel: .find))
    }

    @Test func toggleZoneKeepsSelection() {
        var layout = WindowLayout.default
        layout.toggleZone(.left)
        #expect(layout.left.isVisible == false)
        #expect(layout.left.activePanel == .project)
        layout.toggleZone(.left)
        #expect(layout.left.isVisible)
    }

    @Test(arguments: [
        (PanelZone.left, 10.0, 160.0), (.left, 5000, 900), (.left, 333, 333),
        (.bottom, 10, 100), (.bottom, .infinity, 100), (.right, .nan, 160),
    ])
    func resizeClampsToZoneLimits(zone: PanelZone, requested: Double, expected: Double) {
        var layout = WindowLayout.default
        layout.resize(zone, to: requested)
        #expect(layout[zone].size == expected)
    }

    @Test func reconcileReplacesUnknownPanelAndHidesEmptyZone() {
        var stored = WindowLayout.default
        stored.left.activePanel = "removedPanel"
        stored.right = ZoneState(isVisible: true, size: 20, activePanel: "ghost")
        let layout = stored.reconciled(with: standard)
        #expect(layout.left.activePanel == .project)
        #expect(layout.right == ZoneState(isVisible: false, size: 160, activePanel: nil))
    }

    @Test func reconcileKeepsValidSelection() {
        var stored = WindowLayout.default
        stored.bottom.activePanel = .gitLog
        #expect(stored.reconciled(with: standard).bottom.activePanel == .gitLog)
    }

    @Test func missingZonesAndFieldsFallBackToDefaults() throws {
        let json = #"{"left":{"size":333},"bottom":{"isVisible":false,"size":150,"activePanel":"find"}}"#
        let layout = try JSONDecoder().decode(WindowLayout.self, from: Data(json.utf8))
        #expect(layout.left == ZoneState(isVisible: true, size: 333, activePanel: .project))
        #expect(layout.bottom == ZoneState(isVisible: false, size: 150, activePanel: .find))
        #expect(layout.right == WindowLayout.default.right)
    }

    @Test func layoutRoundTripsThroughJSON() throws {
        var layout = WindowLayout.default
        layout.showPanel(.find, in: .bottom)
        layout.resize(.left, to: 412.5)
        let data = try JSONEncoder().encode(layout)
        #expect(try JSONDecoder().decode(WindowLayout.self, from: data) == layout)
    }
}

@MainActor
@Suite struct ProjectLayoutTests {
    private let project = ProjectLocation(path: "/tmp/demo")
    private let panels: [PanelZone: [PanelID]] = [
        .left: [.project, .commit],
        .bottom: [.terminal, .gitLog, .find],
    ]

    @Test func newProjectStartsWithDefaultLayout() {
        let store = InMemoryLayoutStore()
        let model = ProjectLayout(project: project, panels: panels, store: store)
        #expect(model.layout == WindowLayout.default.reconciled(with: panels))
        #expect(store.saved.isEmpty)
    }

    @Test func changesAreSavedAndRestoredForTheSameProject() {
        let store = InMemoryLayoutStore()
        let first = ProjectLayout(project: project, panels: panels, store: store)
        first.togglePanel(.commit)
        first.resize(.left, to: 350)
        first.showPanel(.gitLog)
        first.resize(.bottom, to: 300)
        first.toggleZone(.bottom)

        // «Перезапуск»: новая модель над тем же хранилищем.
        let restored = ProjectLayout(project: project, panels: panels, store: store)
        #expect(restored.layout == first.layout)
        #expect(restored.layout.left == ZoneState(isVisible: true, size: 350, activePanel: .commit))
        #expect(restored.layout.bottom == ZoneState(isVisible: false, size: 300, activePanel: .gitLog))
    }

    @Test func layoutsAreKeptPerProject() {
        let store = InMemoryLayoutStore()
        let other = ProjectLocation(path: "/tmp/other")
        ProjectLayout(project: project, panels: panels, store: store).toggleZone(.left)
        let untouched = ProjectLayout(project: other, panels: panels, store: store)
        #expect(untouched.layout.left.isVisible)
    }

    @Test func unchangedLayoutIsNotSavedAgain() {
        let store = InMemoryLayoutStore()
        let model = ProjectLayout(project: project, panels: panels, store: store)
        model.showPanel(.project)
        model.resize(.left, to: 280)
        #expect(store.saveCount == 0)
    }

    @Test func unknownPanelsAndEmptyZonesAreIgnored() {
        let store = InMemoryLayoutStore()
        let model = ProjectLayout(project: project, panels: panels, store: store)
        model.showPanel("nope")
        model.togglePanel("nope")
        model.toggleZone(.right)
        #expect(model.layout == WindowLayout.default.reconciled(with: panels))
        #expect(store.saveCount == 0)
    }

    @Test func hiddenZoneIgnoresResize() {
        let store = InMemoryLayoutStore()
        let model = ProjectLayout(project: project, panels: panels, store: store)
        model.toggleZone(.bottom)
        model.resize(.bottom, to: 120)
        #expect(model.layout.bottom.size == 240)
    }

    @Test func reportsZoneAndVisibilityOfPanels() {
        let model = ProjectLayout(project: project, panels: panels, store: InMemoryLayoutStore())
        #expect(model.zone(of: .find) == .bottom)
        #expect(model.zone(of: "nope") == nil)
        #expect(model.isShowing(.project))
        #expect(model.isShowing(.commit) == false)
        model.toggleZone(.left)
        #expect(model.isShowing(.project) == false)
    }
}

@MainActor
final class InMemoryLayoutStore: WindowLayoutStore {
    private(set) var saved: [ProjectLocation: WindowLayout] = [:]
    private(set) var saveCount = 0

    func loadLayout(for project: ProjectLocation) -> WindowLayout? { saved[project] }

    func saveLayout(_ layout: WindowLayout, for project: ProjectLocation) {
        saved[project] = layout
        saveCount += 1
    }
}
