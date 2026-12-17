import Foundation

/// Сторона конфликта глазами пользователя, как в JetBrains: «Yours» — его изменения,
/// «Theirs» — вливаемые или те, на которые переносят.
public enum ConflictSide: Equatable, Sendable, CaseIterable {
    case yours
    case theirs

    /// Стадия git для этой стороны. При rebase git меняет стороны местами: «ours» — upstream,
    /// на который переносят, «theirs» — переносимый коммит пользователя (JetBrains тоже
    /// переворачивает их для rebase). Merge, cherry-pick, revert: «yours» — текущая ветка.
    public func stage(during operation: InProgressOperation) -> ConflictStage {
        let reversed = operation == .rebase
        switch self {
        case .yours: return reversed ? .theirs : .ours
        case .theirs: return reversed ? .ours : .theirs
        }
    }

    public var title: String {
        switch self {
        case .yours: String(localized: "Yours", table: "Core", comment: "Conflict side: the user’s own changes")
        case .theirs: String(localized: "Theirs", table: "Core", comment: "Conflict side: incoming changes")
        }
    }
}

/// Что стало с файлом на одной стороне конфликта.
public enum ConflictSideChange: Equatable, Sendable {
    case modified
    case added
    case deleted
    /// Файла на этой стороне нет и не было (rename/rename, добавление другой стороной).
    case absent

    /// На этой стороне есть версия файла, её можно взять целиком.
    public var hasContent: Bool { self == .modified || self == .added }
}

extension ConflictKind {
    /// Изменение на стадии git (по двум буквам `git status`: первая — ours, вторая — theirs).
    public func change(at stage: ConflictStage) -> ConflictSideChange {
        let (ours, theirs): (ConflictSideChange, ConflictSideChange) =
            switch self {
            case .bothModified: (.modified, .modified)
            case .bothAdded: (.added, .added)
            case .bothDeleted: (.deleted, .deleted)
            case .deletedByThem: (.modified, .deleted)
            case .deletedByUs: (.deleted, .modified)
            case .addedByUs: (.added, .absent)
            case .addedByThem: (.absent, .added)
            }
        return stage == .ours ? ours : theirs
    }

    /// Изменение на стороне пользователя во время `operation`.
    public func change(on side: ConflictSide, during operation: InProgressOperation) -> ConflictSideChange {
        change(at: side.stage(during: operation))
    }
}

/// Правила разрешения конфликта целым файлом (Accept Yours / Accept Theirs).
public enum ConflictRules {
    /// Взять сторону: есть версия файла — она, иначе сторона его удалила — удаление.
    public static func resolution(
        for kind: ConflictKind, accepting side: ConflictSide, during operation: InProgressOperation
    ) -> ConflictFileResolution {
        let stage = side.stage(during: operation)
        return kind.change(at: stage).hasContent ? .take(stage) : .delete
    }

    /// Описание конфликта глазами пользователя: «Both modified», «Deleted by them».
    public static func description(of kind: ConflictKind, during operation: InProgressOperation) -> String {
        let yours = kind.change(on: .yours, during: operation)
        let theirs = kind.change(on: .theirs, during: operation)
        switch (yours, theirs) {
        case (.modified, .modified): return String(localized: "Both modified", table: "Core", comment: "Conflicted file: both sides modified it")
        case (.added, .added): return String(localized: "Both added", table: "Core", comment: "Conflicted file: both sides added it")
        case (.deleted, .deleted): return String(localized: "Both deleted", table: "Core", comment: "Conflicted file: both sides deleted it")
        case (.deleted, .modified): return String(localized: "Deleted by you, modified by them", table: "Core", comment: "Conflicted file description")
        case (.modified, .deleted): return String(localized: "Modified by you, deleted by them", table: "Core", comment: "Conflicted file description")
        case (.absent, .added): return String(localized: "Added by them", table: "Core", comment: "Conflicted file description")
        case (.added, .absent): return String(localized: "Added by you", table: "Core", comment: "Conflicted file description")
        default: return englishDescription(of: kind, during: operation)
        }
    }

    /// То же по-английски, независимо от языка интерфейса: для промпта агенту.
    static func englishDescription(of kind: ConflictKind, during operation: InProgressOperation) -> String {
        let yours = kind.change(on: .yours, during: operation)
        let theirs = kind.change(on: .theirs, during: operation)
        if yours == theirs {
            return "Both \(verb(yours))"
        }
        // Удаление важнее: именно его пользователь должен заметить.
        if yours == .deleted { return "Deleted by you, \(verb(theirs)) by them" }
        if theirs == .deleted { return "\(verb(yours).capitalizedFirst) by you, deleted by them" }
        if yours == .absent { return "Added by them" }
        if theirs == .absent { return "Added by you" }
        return "\(verb(yours).capitalizedFirst) by you, \(verb(theirs)) by them"
    }

    private static func verb(_ change: ConflictSideChange) -> String {
        switch change {
        case .modified: "modified"
        case .added: "added"
        case .deleted: "deleted"
        case .absent: "absent"
        }
    }
}

extension String {
    fileprivate var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}
