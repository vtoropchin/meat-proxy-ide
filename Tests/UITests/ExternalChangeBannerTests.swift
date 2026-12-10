import Core
import Testing
@testable import UI

@MainActor
@Suite struct ExternalChangeBannerTests {
    @Test func messageNamesFileAndKind() {
        let modified = OpenFileConflict(path: "src/main.swift", kind: .modified)
        let deleted = OpenFileConflict(path: "src/main.swift", kind: .deleted)
        #expect(ExternalChangeBanner.message(for: modified).contains("«main.swift» изменён"))
        #expect(ExternalChangeBanner.message(for: deleted).contains("«main.swift» удалён"))
        #expect(ExternalChangeBanner.reloadTitle(for: modified) == "Перезагрузить")
        #expect(ExternalChangeBanner.reloadTitle(for: deleted) == "Закрыть без сохранения")
    }
}
