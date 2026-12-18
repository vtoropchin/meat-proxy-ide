import Core
import Foundation

/// Настройки push в UserDefaults: защищённые ветки (`push.protectedBranches`) и выбор тегов
/// (`push.tagsEnabled`, `push.tagsMode`).
@MainActor
final class UserDefaultsPushSettingsStore: PushSettingsStoring {
    static let protectedBranchesKey = "push.protectedBranches"
    static let tagsEnabledKey = "push.tagsEnabled"
    static let tagsModeKey = "push.tagsMode"
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func loadProtectedBranches() -> String? {
        defaults.string(forKey: Self.protectedBranchesKey)
    }

    func saveProtectedBranches(_ text: String) {
        defaults.set(text, forKey: Self.protectedBranchesKey)
    }

    func loadTagsChoice() -> PushTagsChoice? {
        guard defaults.object(forKey: Self.tagsEnabledKey) != nil else { return nil }
        let mode = defaults.string(forKey: Self.tagsModeKey).flatMap(PushTagsMode.init(rawValue:)) ?? .all
        return PushTagsChoice(isEnabled: defaults.bool(forKey: Self.tagsEnabledKey), mode: mode)
    }

    func saveTagsChoice(_ choice: PushTagsChoice) {
        defaults.set(choice.isEnabled, forKey: Self.tagsEnabledKey)
        defaults.set(choice.mode.rawValue, forKey: Self.tagsModeKey)
    }
}
