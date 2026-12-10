/// Статус файла для показа в дереве проекта (цвет имени).
public enum FileTreeStatus: Equatable, Sendable {
    case unchanged
    case modified
    case added
    case renamed
    case untracked
    case deleted
    case conflicted
    case ignored
}

/// Статусы файлов рабочего дерева по снимку `git status`: путь → статус.
///
/// Каталог, внутри которого есть изменения, получает `modified` (как подсветка каталогов с
/// изменёнными файлами в JetBrains). Игнорируемость дерево определяет само при загрузке
/// каталога, здесь только то, что сообщил статус.
public struct FileStatusMap: Equatable, Sendable {
    private var files: [RepoPath: FileTreeStatus] = [:]
    private var changedDirectories: Set<RepoPath> = []

    public init() {}

    public init(_ status: WorkingTreeStatus?) {
        guard let status else { return }
        for entry in status.entries {
            let value = Self.status(of: entry)
            guard value != .unchanged else { continue }
            let path = Self.trimmed(entry.path)
            files[path] = value
            guard value != .ignored else { continue }
            var components = path.rawValue.split(separator: "/", omittingEmptySubsequences: true)
            components.removeLast()
            while !components.isEmpty {
                let directory = RepoPath(components.joined(separator: "/"))
                if !changedDirectories.insert(directory).inserted { break }
                components.removeLast()
            }
        }
    }

    /// Статус файла или каталога по пути относительно корня (без `/` на конце).
    public func status(of path: RepoPath, isDirectory: Bool) -> FileTreeStatus {
        if let value = files[path] { return value }
        if isDirectory, changedDirectories.contains(path) { return .modified }
        return .unchanged
    }

    /// Статус одной строки `git status`; при изменениях с двух сторон побеждает более важное.
    static func status(of entry: StatusEntry) -> FileTreeStatus {
        switch entry.kind {
        case .conflicted: return .conflicted
        case .untracked: return .untracked
        case .ignored: return .ignored
        case .tracked: break
        }
        let changes = [entry.index, entry.workTree].compactMap { $0 }
        if entry.index == .added { return .added }
        if changes.contains(.renamed) || changes.contains(.copied) { return .renamed }
        if changes.contains(.deleted) { return .deleted }
        if changes.isEmpty { return .unchanged }
        return .modified
    }

    private static func trimmed(_ path: RepoPath) -> RepoPath {
        var raw = path.rawValue
        while raw.hasSuffix("/") { raw.removeLast() }
        return raw == path.rawValue ? path : RepoPath(raw)
    }
}
