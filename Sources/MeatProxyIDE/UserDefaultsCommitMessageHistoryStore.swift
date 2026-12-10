import Core
import Foundation

/// История сообщений коммитов в UserDefaults: массив строк под ключом с путём репозитория.
@MainActor
final class UserDefaultsCommitMessageHistoryStore: CommitMessageHistoryStore {
    private let defaults: UserDefaults
    private static let keyPrefix = "commitMessages:"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func loadMessages(for root: RepositoryRoot) -> [String] {
        defaults.stringArray(forKey: Self.keyPrefix + root.path) ?? []
    }

    func saveMessages(_ messages: [String], for root: RepositoryRoot) {
        defaults.set(messages, forKey: Self.keyPrefix + root.path)
    }
}
