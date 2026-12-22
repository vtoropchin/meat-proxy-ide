import Foundation

/// Группа списка изменений панели коммита.
public enum ChangeGroup: String, CaseIterable, Sendable {
    /// Изменения отслеживаемых файлов относительно HEAD.
    case changes
    /// Неотслеживаемые файлы (unversioned).
    case unversioned
    /// Неразрешённые конфликты слияния: в коммит из панели не входят.
    case conflicts

    public var title: String {
        switch self {
        case .changes: String(localized: "Changes", table: "Core", comment: "Commit panel group of tracked changes")
        case .unversioned: String(localized: "Unversioned Files", table: "Core", comment: "Commit panel group of untracked files")
        case .conflicts: String(localized: "Merge Conflicts", table: "Core", comment: "Commit panel group of conflicted files")
        }
    }

    /// Можно ли включать файлы группы в коммит.
    public var isSelectable: Bool { self != .conflicts }
}

/// Изменение файла относительно HEAD — то, что показывает панель (staging скрыт).
public enum CommitFileStatus: Equatable, Sendable {
    case modified
    case added
    case deleted
    case renamed
    case untracked
    case conflicted

    /// Сводит две стороны `git status` (HEAD → индекс → рабочее дерево) к изменению
    /// HEAD → рабочее дерево. `nil` — относительно HEAD изменений нет (добавлен в индекс
    /// и удалён с диска) или файл игнорируется.
    public init?(_ entry: StatusEntry) {
        switch entry.kind {
        case .ignored: return nil
        case .untracked: self = .untracked
        case .conflicted: self = .conflicted
        case .tracked:
            switch (entry.index, entry.workTree) {
            case (nil, nil): return nil
            case (.added?, .deleted?): return nil
            case (.added?, _), (.copied?, _): self = .added
            case (_, .deleted?), (.deleted?, _): self = .deleted
            case (.renamed?, _): self = .renamed
            default: self = .modified
            }
        }
    }
}

/// Группы изменений рабочего дерева для списка файлов панели коммита.
public enum ChangeSections {
    /// Непустые группы в порядке `ChangeGroup.allCases`, файлы — в порядке git. Путь входит один раз:
    /// после `git rm --cached` git сообщает его дважды, остаётся изменение отслеживаемого файла.
    public static func build(from status: WorkingTreeStatus) -> [CommitFileSection] {
        var byGroup: [ChangeGroup: [CommitFile]] = [:]
        let tracked = Set(status.entries.filter { $0.kind == .tracked }.map(\.path))
        for entry in status.entries {
            guard let fileStatus = CommitFileStatus(entry) else { continue }
            if fileStatus == .untracked, tracked.contains(entry.path) { continue }
            let (group, change): (ChangeGroup, FileDiff.Change) = switch fileStatus {
            case .untracked: (.unversioned, .added)
            case .conflicted: (.conflicts, .modified)
            case .modified: (.changes, .modified)
            case .added: (.changes, .added)
            case .deleted: (.changes, .deleted)
            case .renamed: (.changes, .renamed)
            }
            byGroup[group, default: []].append(CommitFile(path: entry.path, oldPath: entry.originalPath, change: change))
        }
        return ChangeGroup.allCases.compactMap { group in
            byGroup[group].map { CommitFileSection(group: group, files: $0) }
        }
    }
}
