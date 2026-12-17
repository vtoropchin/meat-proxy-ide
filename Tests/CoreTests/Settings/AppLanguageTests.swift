import Testing
@testable import Core

@Suite struct AppLanguageTests {
    @Test func appleLanguagesValues() {
        #expect(AppLanguage.system.appleLanguages == nil)
        #expect(AppLanguage.english.appleLanguages == ["en"])
        #expect(AppLanguage.russian.appleLanguages == ["ru"])
    }

    @Test(arguments: [
        (nil, AppLanguage.system),
        ([], .system),
        (["ru"], .russian),
        (["ru-RU", "en"], .russian),
        (["en"], .english),
        (["en-GB"], .english),
        (["EN_us"], .english),
        (["de", "ru"], .system),
    ] as [([String]?, AppLanguage)])
    func readsStoredValue(stored: [String]?, expected: AppLanguage) {
        #expect(AppLanguage(appleLanguages: stored) == expected)
    }

    @Test(arguments: AppLanguage.allCases)
    func roundTrips(language: AppLanguage) {
        #expect(AppLanguage(appleLanguages: language.appleLanguages) == language)
    }
}

@MainActor
@Suite struct LanguageSettingsModelTests {
    private final class Store: AppLanguageStore {
        var value: [String]?
        var saves: [[String]?] = []

        init(_ value: [String]?) { self.value = value }

        func loadAppleLanguages() -> [String]? { value }
        func saveAppleLanguages(_ languages: [String]?) {
            value = languages
            saves.append(languages)
        }
    }

    @Test func startsFromStoredValue() {
        #expect(LanguageSettingsModel(store: Store(nil)).selection == .system)
        #expect(LanguageSettingsModel(store: Store(["ru"])).selection == .russian)
    }

    @Test func selectingPersistsAndAsksForRestart() {
        let store = Store(nil)
        let model = LanguageSettingsModel(store: store)
        #expect(model.select(.russian))
        #expect(model.selection == .russian)
        #expect(store.value == ["ru"])
    }

    @Test func selectingSystemRemovesTheValue() {
        let store = Store(["en"])
        let model = LanguageSettingsModel(store: store)
        #expect(model.select(.system))
        #expect(store.saves == [nil])
    }

    @Test func selectingTheSameLanguageDoesNothing() {
        let store = Store(["en"])
        let model = LanguageSettingsModel(store: store)
        #expect(!model.select(.english))
        #expect(store.saves.isEmpty)
    }

    @Test func returningToTheLaunchLanguageNeedsNoRestart() {
        let store = Store(nil)
        let model = LanguageSettingsModel(store: store)
        #expect(model.select(.russian))
        #expect(!model.select(.system))
        #expect(store.value == nil)
    }
}
