import Core
import Testing
@testable import UI

@MainActor
@Suite struct ExternalChangeBannerTests {
    @Test func messageNamesFileAndKind() {
        let modified = OpenFileConflict(path: "src/main.swift", kind: .modified)
        let deleted = OpenFileConflict(path: "src/main.swift", kind: .deleted)
        #expect(ExternalChangeBanner.message(for: modified).contains("“main.swift” was changed on disk"))
        #expect(ExternalChangeBanner.message(for: deleted).contains("“main.swift” was deleted from disk"))
        #expect(ExternalChangeBanner.reloadTitle(for: modified) == "Reload")
        #expect(ExternalChangeBanner.reloadTitle(for: deleted) == "Close Without Saving")
    }
}
