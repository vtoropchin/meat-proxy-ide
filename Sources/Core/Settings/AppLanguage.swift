import Observation

/// Язык интерфейса, выбранный в Settings. Значение живёт в ключе `AppleLanguages` домена приложения.
public enum AppLanguage: String, CaseIterable, Sendable {
    case system
    case english
    case russian

    /// Значение `AppleLanguages`; `nil` — ключа нет, язык выбирает система.
    public var appleLanguages: [String]? {
        switch self {
        case .system: nil
        case .english: ["en"]
        case .russian: ["ru"]
        }
    }

    /// Выбор по сохранённому значению: смотрится первый язык, незнакомый — `system`.
    public init(appleLanguages: [String]?) {
        let code = appleLanguages?.first?.lowercased().split { $0 == "-" || $0 == "_" }.first
        self = switch code {
        case "en": .english
        case "ru": .russian
        default: .system
        }
    }
}

/// Хранилище `AppleLanguages` домена приложения (реализация — Main). `nil` — ключа нет.
@MainActor
public protocol AppLanguageStore {
    func loadAppleLanguages() -> [String]?
    func saveAppleLanguages(_ languages: [String]?)
}

/// Выбор языка в окне Settings. Язык применяется после перезапуска.
@MainActor
@Observable
public final class LanguageSettingsModel {
    public private(set) var selection: AppLanguage
    /// Выбор, с которым приложение запущено: возврат к нему перезапуска не требует.
    @ObservationIgnored private let launchSelection: AppLanguage
    @ObservationIgnored private let store: any AppLanguageStore

    public init(store: any AppLanguageStore) {
        self.store = store
        let stored = AppLanguage(appleLanguages: store.loadAppleLanguages())
        selection = stored
        launchSelection = stored
    }

    /// Запомнить выбор. Возвращает `true`, если его стоит предложить применить перезапуском.
    @discardableResult
    public func select(_ language: AppLanguage) -> Bool {
        guard selection != language else { return false }
        selection = language
        store.saveAppleLanguages(language.appleLanguages)
        return language != launchSelection
    }
}
