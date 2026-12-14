import Core
import Foundation

/// Режим Markdown-вкладок в UserDefaults (ключ `editor.markdownViewMode`).
@MainActor
final class UserDefaultsMarkdownViewModeStore: MarkdownViewModeStore {
    static let key = "editor.markdownViewMode"
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func loadMode() -> MarkdownViewMode? {
        defaults.string(forKey: Self.key).flatMap(MarkdownViewMode.init(rawValue:))
    }

    func saveMode(_ mode: MarkdownViewMode) {
        defaults.set(mode.rawValue, forKey: Self.key)
    }
}
