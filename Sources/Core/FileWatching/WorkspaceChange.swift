/// Что изменилось в рабочем дереве и в git за одну пачку событий.
public struct WorkspaceChange: Equatable, Sendable {
    /// Изменённые пути рабочего дерева, которые git не игнорирует (каталоги — с `/` на конце).
    public var paths: Set<RepoPath>
    /// Изменились HEAD, индекс, ссылки, конфигурация или состояние операции git.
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

/// Разбор событий файловой системы: пути рабочего дерева, служебные файлы git и шум.
///
/// Шум — то, что не меняет видимого состояния и что git пишет сам при чтении: объекты,
/// журналы ссылок, файлы блокировок, FETCH_HEAD. Без этого фильтра собственное
/// обновление статуса порождало бы новые события (цикл обновлений).
public struct FileEventClassifier: Sendable {
    public struct Result: Equatable, Sendable {
        /// Кандидаты рабочего дерева (до проверки .gitignore).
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
    public let metadataDirectories: [String]

    /// `root` — корень рабочего дерева; `metadataDirectories` — git-dir и common-dir.
    /// Каталог `.git` в корне считается служебным всегда.
    public init(root: String, metadataDirectories: [String] = []) {
        self.root = Self.trimmed(root)
        var directories = metadataDirectories.map(Self.trimmed)
        let defaultGitDirectory = self.root + "/.git"
        if !directories.contains(defaultGitDirectory) { directories.append(defaultGitDirectory) }
        self.metadataDirectories = directories
    }

    public func classify(_ events: [FileSystemEvent]) -> Result {
        var result = Result()
        for event in events {
            if event.requiresRescan { result.requiresRescan = true }
            let path = Self.trimmed(event.path)
            if let relative = metadataRelativePath(path) {
                if Self.isSignificantMetadata(relative) { result.gitMetadataChanged = true }
                continue
            }
            guard let relative = Self.relative(path, to: root) else { continue }
            if relative.isEmpty {
                // Событие самого корня: без подробностей — только полное перечитывание.
                if event.requiresRescan { result.requiresRescan = true }
                continue
            }
            // Служебные каталоги вложенных репозиториев (подмодули) — не рабочее дерево.
            if relative.split(separator: "/").contains(".git") { continue }
            result.paths.insert(RepoPath(event.isDirectory ? relative + "/" : relative))
        }
        return result
    }

    /// Путь относительно служебного каталога git, если событие внутри него.
    private func metadataRelativePath(_ path: String) -> String? {
        for directory in metadataDirectories {
            if let relative = Self.relative(path, to: directory) { return relative }
        }
        return nil
    }

    /// Значимые служебные файлы: всё, кроме того, что git пишет при чтении и обслуживании.
    static func isSignificantMetadata(_ relative: String) -> Bool {
        if relative.isEmpty { return true }
        let first = relative.split(separator: "/", maxSplits: 1).first.map(String.init) ?? relative
        if ["objects", "logs", "hooks", "lfs", "fsmonitor--daemon"].contains(first) { return false }
        if relative.hasSuffix(".lock") { return false }
        let name = relative.split(separator: "/").last.map(String.init) ?? relative
        if ["FETCH_HEAD", "COMMIT_EDITMSG", "ORIG_HEAD", "gc.pid", "gc.log", "description"]
            .contains(name), !relative.contains("/")
        {
            return false
        }
        // Временные файлы git при атомарной записи индекса/ссылок (tmp_*, *.tmp).
        if name.hasPrefix("tmp_") || name.hasSuffix(".tmp") { return false }
        return true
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
