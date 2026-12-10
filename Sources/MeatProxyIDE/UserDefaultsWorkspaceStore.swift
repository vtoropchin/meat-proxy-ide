import Core
import Foundation

/// Хранилище рабочего пространства в UserDefaults: списки путей под двумя ключами.
@MainActor
final class UserDefaultsWorkspaceStore: WorkspaceStore {
    private let defaults: UserDefaults
    private static let recentKey = "workspace.recentProjects"
    private static let openKey = "workspace.openProjects"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func loadRecent() -> [ProjectLocation] { load(Self.recentKey) }
    func saveRecent(_ projects: [ProjectLocation]) { save(projects, Self.recentKey) }
    func loadOpen() -> [ProjectLocation] { load(Self.openKey) }
    func saveOpen(_ projects: [ProjectLocation]) { save(projects, Self.openKey) }

    private func load(_ key: String) -> [ProjectLocation] {
        (defaults.stringArray(forKey: key) ?? []).map(ProjectLocation.init(path:))
    }

    private func save(_ projects: [ProjectLocation], _ key: String) {
        defaults.set(projects.map(\.path), forKey: key)
    }
}
