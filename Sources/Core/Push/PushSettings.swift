import Foundation
import Observation

/// Какие теги отправлять вместе с push.
public enum PushTagsMode: String, CaseIterable, Sendable {
    /// Все теги (`--tags`).
    case all
    /// Аннотированные теги отправляемых коммитов (`--follow-tags`).
    case currentBranch
}

/// Последний выбор «Push tags» в окне Push: запоминается между запусками.
public struct PushTagsChoice: Equatable, Sendable {
    public var isEnabled: Bool
    public var mode: PushTagsMode

    public init(isEnabled: Bool = false, mode: PushTagsMode = .all) {
        self.isEnabled = isEnabled
        self.mode = mode
    }
}

/// Хранилище настроек push (реализация — Main, UserDefaults).
@MainActor
public protocol PushSettingsStoring {
    /// Список защищённых веток в том виде, как его ввёл пользователь; `nil` — не задан (по умолчанию).
    func loadProtectedBranches() -> String?
    func saveProtectedBranches(_ text: String)
    func loadTagsChoice() -> PushTagsChoice?
    func saveTagsChoice(_ choice: PushTagsChoice)
}

/// Защищённые ветки: в них Force Push запрещён. Список — имена через запятую, `*` в имени —
/// любая последовательность символов (`release/*`). Регистр различается, как в git.
public enum ProtectedBranches {
    public static let defaultText = "main, master"

    /// Шаблоны из текста: разделители — запятая, точка с запятой, пробел, перевод строки.
    public static func patterns(from text: String) -> [String] {
        text.split(whereSeparator: { ",; \t\n".contains($0) }).map(String.init)
    }

    public static func isProtected(_ branch: String, patterns: [String]) -> Bool {
        patterns.contains { matches(branch, pattern: $0) }
    }

    static func matches(_ name: String, pattern: String) -> Bool {
        let parts = pattern.split(separator: "*", omittingEmptySubsequences: false).map(String.init)
        guard parts.count > 1 else { return name == pattern }
        guard name.hasPrefix(parts[0]) else { return false }
        var rest = Substring(name.dropFirst(parts[0].count))
        for part in parts[1..<(parts.count - 1)] where !part.isEmpty {
            guard let range = rest.range(of: part) else { return false }
            rest = rest[range.upperBound...]
        }
        let last = parts[parts.count - 1]
        return rest.count >= last.count && rest.hasSuffix(last)
    }
}

/// Настройки push, общие для окна Push и Settings ▸ Git: защищённые ветки и выбор тегов.
/// Одна модель на приложение (создаёт Main).
@MainActor
@Observable
public final class PushSettingsModel {
    /// Список защищённых веток, как введён (редактируется в Settings ▸ Git).
    public var protectedBranchesText: String {
        didSet {
            guard protectedBranchesText != oldValue else { return }
            store?.saveProtectedBranches(protectedBranchesText)
        }
    }

    /// Выбор «Push tags» последнего окна Push.
    public var tags: PushTagsChoice {
        didSet {
            guard tags != oldValue else { return }
            store?.saveTagsChoice(tags)
        }
    }

    @ObservationIgnored private let store: (any PushSettingsStoring)?

    /// `store == nil` — настройки живут только в памяти.
    public init(store: (any PushSettingsStoring)? = nil) {
        self.store = store
        protectedBranchesText = store?.loadProtectedBranches() ?? ProtectedBranches.defaultText
        tags = store?.loadTagsChoice() ?? PushTagsChoice()
    }

    public var protectedPatterns: [String] { ProtectedBranches.patterns(from: protectedBranchesText) }

    public func isProtected(_ branch: String) -> Bool {
        ProtectedBranches.isProtected(branch, patterns: protectedPatterns)
    }

    public func resetProtectedBranches() {
        protectedBranchesText = ProtectedBranches.defaultText
    }
}
