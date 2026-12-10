import Core
import Foundation

/// Раскладка окон проектов в UserDefaults: JSON под ключом с путём проекта.
@MainActor
final class UserDefaultsWindowLayoutStore: WindowLayoutStore {
    private let defaults: UserDefaults
    private static let keyPrefix = "windowLayout:"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func loadLayout(for project: ProjectLocation) -> WindowLayout? {
        guard let data = defaults.data(forKey: Self.key(project)) else { return nil }
        // Нечитаемая (старая или повреждённая) раскладка — как отсутствующая: окно откроется по умолчанию.
        return try? JSONDecoder().decode(WindowLayout.self, from: data)
    }

    func saveLayout(_ layout: WindowLayout, for project: ProjectLocation) {
        guard let data = try? JSONEncoder().encode(layout) else { return }
        defaults.set(data, forKey: Self.key(project))
    }

    private static func key(_ project: ProjectLocation) -> String {
        keyPrefix + project.path
    }
}
