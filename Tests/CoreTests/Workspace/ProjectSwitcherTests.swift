import Testing
@testable import Core

@Suite struct ProjectSwitcherTests {
    private let alpha = ProjectLocation(path: "/Users/me/dev/alpha")
    private let beta = ProjectLocation(path: "/Users/me/beta")
    private let gamma = ProjectLocation(path: "/srv/gamma")
    private let delta = ProjectLocation(path: "/srv/Delta")

    private func switcher(
        current: ProjectLocation, open: [ProjectLocation], recent: [ProjectLocation]
    ) -> ProjectSwitcher {
        ProjectSwitcher(
            sections: ProjectMenu.sections(current: current, open: open, recent: recent, homeDirectory: "/Users/me"))
    }

    private var standard: ProjectSwitcher {
        switcher(current: beta, open: [alpha, beta], recent: [gamma, delta])
    }

    private let actionIDs = ["action:open", "action:clone"]

    private func projectID(_ project: ProjectLocation) -> String {
        "project:" + project.path
    }

    // MARK: Состав

    @Test func actionsComeFirstThenOpenThenRecent() {
        let switcher = standard
        #expect(switcher.rows.map(\.id) == actionIDs + [alpha, beta, gamma, delta].map(projectID))
        #expect(switcher.sections.map(\.title) == ["Open Projects", "Recent Projects"])
    }

    @Test func actionTitles() {
        #expect(ProjectSwitcher.Action.allCases.map(\.title) == ["Open…", "Clone Repository…"])
    }

    @Test func rowRemembersItsSection() {
        let kinds = standard.rows.compactMap { row -> ProjectMenu.Section.Kind? in
            guard case .project(_, let kind) = row else { return nil }
            return kind
        }
        #expect(kinds == [.open, .open, .recent, .recent])
    }

    @Test func withoutProjectsOnlyActions() {
        let switcher = switcher(current: alpha, open: [], recent: [])
        #expect(switcher.rows.map(\.id) == actionIDs)
        #expect(switcher.sections.isEmpty)
    }

    // MARK: Фильтр

    @Test(arguments: ["gam", "GAM", "  gam  "])
    func filtersByNameIgnoringCaseAndOuterSpaces(query: String) {
        var switcher = standard
        switcher.filter = query
        #expect(switcher.rows.map(\.id) == actionIDs + [projectID(gamma)])
    }

    @Test func nameMatchIgnoresCaseOfTheName() {
        var switcher = standard
        switcher.filter = "delta"
        #expect(switcher.rows.map(\.id) == actionIDs + [projectID(delta)])
    }

    @Test func filtersByFullPath() {
        var switcher = standard
        switcher.filter = "/users/me/dev"
        #expect(switcher.rows.map(\.id) == actionIDs + [projectID(alpha)])
    }

    @Test func filtersByDisplayedPath() {
        var switcher = standard
        switcher.filter = "~/b"
        #expect(switcher.rows.map(\.id) == actionIDs + [projectID(beta)])
    }

    @Test func sectionsWithoutMatchesDisappear() {
        var switcher = standard
        switcher.filter = "srv"
        #expect(switcher.sections.map(\.kind) == [.recent])
    }

    @Test func actionsStayWhenNothingMatches() {
        var switcher = standard
        switcher.filter = "zzz"
        #expect(switcher.rows.map(\.id) == actionIDs)
        #expect(switcher.sections.isEmpty)
    }

    @Test func clearingTheFilterRestoresAllRows() {
        var switcher = standard
        switcher.filter = "gam"
        switcher.filter = ""
        #expect(switcher.rows == standard.rows)
    }

    // MARK: Начальная подсветка

    @Test func startsOnTheCurrentProject() {
        #expect(standard.selectedID == projectID(beta))
    }

    @Test func startsOnTheCurrentProjectFromRecent() {
        let switcher = switcher(current: delta, open: [alpha], recent: [gamma, delta])
        #expect(switcher.selectedID == projectID(delta))
    }

    @Test func withoutCurrentStartsOnTheFirstProject() {
        let switcher = switcher(current: delta, open: [alpha], recent: [gamma])
        #expect(switcher.selectedID == projectID(alpha))
    }

    @Test func withoutProjectsStartsOnTheFirstAction() {
        let switcher = switcher(current: alpha, open: [], recent: [])
        #expect(switcher.selectedID == "action:open")
    }

    // MARK: ↑/↓

    @Test func movesAcrossSections() {
        var switcher = standard
        switcher.move(by: 1)
        #expect(switcher.selectedID == projectID(gamma))
        switcher.move(by: -1)
        switcher.move(by: -1)
        #expect(switcher.selectedID == projectID(alpha))
    }

    @Test func movesFromProjectsToActions() {
        var switcher = standard
        switcher.move(by: -2)
        #expect(switcher.selected == .action(.clone))
    }

    @Test func doesNotWrapAtTheTop() {
        var switcher = standard
        switcher.select(id: "action:open")
        switcher.move(by: -1)
        #expect(switcher.selectedID == "action:open")
    }

    @Test func doesNotWrapAtTheBottom() {
        var switcher = standard
        switcher.select(id: projectID(delta))
        switcher.move(by: 1)
        #expect(switcher.selectedID == projectID(delta))
    }

    @Test func withoutSelectionDownTakesTheFirstRowAndUpTheLast() {
        var switcher = standard
        switcher.filter = "zzz"
        #expect(switcher.selected == nil)
        var up = switcher
        switcher.move(by: 1)
        #expect(switcher.selected == .action(.open))
        up.move(by: -1)
        #expect(up.selected == .action(.clone))
    }

    // MARK: Мышь и смена фильтра

    @Test func hoverMovesTheSameSelection() {
        var switcher = standard
        switcher.select(id: projectID(gamma))
        switcher.move(by: 1)
        #expect(switcher.selectedID == projectID(delta))
    }

    @Test func selectingAnUnknownRowIsIgnored() {
        var switcher = standard
        switcher.select(id: "project:/nowhere")
        #expect(switcher.selectedID == projectID(beta))
    }

    @Test func filterKeepsAVisibleProjectSelected() {
        var switcher = standard
        switcher.select(id: projectID(delta))
        switcher.filter = "srv"
        #expect(switcher.selectedID == projectID(delta))
    }

    @Test func filterMovesSelectionToTheFirstMatch() {
        var switcher = standard
        switcher.filter = "srv"
        #expect(switcher.selectedID == projectID(gamma))
    }

    @Test func filterMovesSelectionFromAnActionToTheFirstMatch() {
        var switcher = standard
        switcher.select(id: "action:clone")
        switcher.filter = "gam"
        #expect(switcher.selectedID == projectID(gamma))
    }

    /// Enter по запросу без совпадений не должен открывать «Open…».
    @Test func filterWithoutMatchesSelectsNothing() {
        var switcher = standard
        switcher.filter = "zzz"
        #expect(switcher.selectedID == nil)
    }

    @Test func clearingTheFilterWithoutSelectionReturnsToTheCurrentProject() {
        var switcher = standard
        switcher.filter = "zzz"
        switcher.filter = ""
        #expect(switcher.selectedID == projectID(beta))
    }
}
