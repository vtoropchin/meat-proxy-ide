import Core
import Foundation

/// Режим списка файлов коммита в Git log в UserDefaults (ключ `gitLog.fileListViewMode`).
@MainActor
final class UserDefaultsCommitFileListViewModeStore: CommitFileListViewModeStore {
    static let key = "gitLog.fileListViewMode"
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func loadMode() -> CommitFileListViewMode? {
        defaults.string(forKey: Self.key).flatMap(CommitFileListViewMode.init(rawValue:))
    }

    func saveMode(_ mode: CommitFileListViewMode) {
        defaults.set(mode.rawValue, forKey: Self.key)
    }
}
