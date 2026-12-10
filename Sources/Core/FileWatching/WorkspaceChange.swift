/// Что изменилось в рабочем дереве и в репозитории за одну пачку событий.
public struct WorkspaceChange: Equatable, Sendable {
    /// Изменённые пути рабочего дерева, которые не игнорируются (каталоги — с `/` на конце).
    public var paths: Set<RepoPath>
    /// Изменились HEAD, индекс, ссылки, конфигурация или состояние операции.
    public var gitMetadataChanged: Bool
    /// События потеряны: дерево и статус нужно перечитать целиком.
    public var requiresRescan: Bool

    public init(paths: Set<RepoPath> = [], gitMetadataChanged: Bool = false, requiresRescan: Bool = false) {
        self.paths = paths
        self.gitMetadataChanged = gitMetadataChanged
        self.requiresRescan = requiresRescan
    }

    public var isEmpty: Bool { paths.isEmpty && !gitMetadataChanged && !requiresRescan }
}

/// Разбор событий файловой системы: пути рабочего дерева, значимые служебные файлы и шум
/// (правила шума задаёт `MetadataLayout` от адаптера VCS).
public struct FileEventClassifier: Sendable {
    public struct Result: Equatable, Sendable {
        /// Кандидаты рабочего дерева (до проверки игнорирования).
        public var paths: Set<RepoPath> = []
        public var gitMetadataChanged = false
        public var requiresRescan = false

        public init(paths: Set<RepoPath> = [], gitMetadataChanged: Bool = false, requiresRescan: Bool = false) {
            self.paths = paths
            self.gitMetadataChanged = gitMetadataChanged
            self.requiresRescan = requiresRescan
        }
    }

    public let root: String
    public let layout: MetadataLayout

    public init(root: String, layout: MetadataLayout) {
        self.root = Self.trimmed(root)
        var layout = layout
        layout.directories = layout.directories.map(Self.trimmed)
        self.layout = layout
    }

    /// Служебные каталоги вне рабочего дерева: их нужно наблюдать отдельно.
    public var directoriesOutsideRoot: [String] {
        layout.directories.filter { Self.relative($0, to: root) == nil }
    }

    public func classify(_ events: [FileSystemEvent]) -> Result {
        var result = Result()
        for event in events {
            if event.requiresRescan { result.requiresRescan = true }
            let path = Self.trimmed(event.path)
            if let relative = metadataRelativePath(path) {
                if layout.isSignificant(relative) { result.gitMetadataChanged = true }
                continue
            }
            guard let relative = Self.relative(path, to: root), !relative.isEmpty else { continue }
            if let marker = layout.nestedMarker, relative.split(separator: "/").contains(Substring(marker)) {
                continue
            }
            result.paths.insert(RepoPath(event.isDirectory ? relative + "/" : relative))
        }
        return result
    }

    /// Путь относительно служебного каталога, если событие внутри него (первый подходящий
    /// по порядку `directories`: свой каталог worktree раньше общего).
    private func metadataRelativePath(_ path: String) -> String? {
        for directory in layout.directories {
            if let relative = Self.relative(path, to: directory) { return relative }
        }
        return nil
    }

    /// Путь `path` относительно `base` (без ведущего `/`), `""` для самого `base`;
    /// `nil`, если `path` вне `base`.
    static func relative(_ path: String, to base: String) -> String? {
        if path == base { return "" }
        let prefix = base == "/" ? "/" : base + "/"
        guard path.hasPrefix(prefix) else { return nil }
        return String(path.dropFirst(prefix.count))
    }

    static func trimmed(_ path: String) -> String {
        var path = path
        while path.count > 1, path.hasSuffix("/") { path.removeLast() }
        return path
    }
}
