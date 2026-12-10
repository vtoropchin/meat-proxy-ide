// Порты Core для наблюдения за файловой системой. Реализации — модуль FileSystem (FSEvents,
// чтение файлов) и модуль Git (правила .gitignore, раскладка служебных каталогов),
// подключаются в Main.

/// Событие файловой системы под наблюдаемым корнем.
public struct FileSystemEvent: Hashable, Sendable {
    /// Абсолютный путь, как его сообщила система (симлинки уже разрешены).
    public var path: String
    public var isDirectory: Bool
    /// События потеряны или корень изменился: состояние нужно перечитать целиком,
    /// а не по отдельным путям.
    public var requiresRescan: Bool

    public init(path: String, isDirectory: Bool = false, requiresRescan: Bool = false) {
        self.path = path
        self.isDirectory = isDirectory
        self.requiresRescan = requiresRescan
    }
}

/// Наблюдение за деревом каталогов.
public protocol FileSystemWatching: Sendable {
    /// Пачки событий под `paths` (абсолютными) в порядке поступления. Частые изменения
    /// склеиваются в пачку реализацией (задержка доставки). Завершение потребителя
    /// (отмена задачи, выход из `for await`) останавливает наблюдение.
    func events(under paths: [String]) -> AsyncStream<[FileSystemEvent]>
}

/// Правила игнорирования репозитория (.gitignore, info/exclude, глобальные исключения).
public protocol IgnoreChecking: Sendable {
    /// Подмножество `paths`, которое система контроля версий игнорирует. Отслеживаемые файлы
    /// игнорируемыми не считаются. Путь каталога передаётся с завершающим `/`.
    func ignoredPaths(_ paths: [RepoPath]) async throws -> Set<RepoPath>
}

/// Где лежат служебные файлы системы контроля версий и какие из них — шум.
///
/// Шум — то, что не меняет видимого состояния и что VCS пишет сама при чтении и
/// обслуживании (объекты, журналы, блокировки). Без его отсева собственное чтение статуса
/// порождало бы новые события — цикл обновлений.
public struct MetadataLayout: Equatable, Sendable {
    /// Абсолютные пути служебных каталогов: свой и общий (у связанного worktree они разные
    /// и лежат вне рабочего дерева).
    public var directories: [String]
    /// Имя служебного каталога вложенных репозиториев в рабочем дереве (подмодули):
    /// события внутри него — не рабочее дерево.
    public var nestedMarker: String?
    /// Шумовые подкаталоги служебного каталога (первый компонент относительного пути).
    public var noiseSubdirectories: Set<String>
    /// Подкаталоги со служебными каталогами вложенных репозиториев (подмодулей): внутри них
    /// шум — шумовые подкаталоги и имена на любой глубине, остальное (HEAD, ссылки, индекс
    /// подмодуля) значимо — меняет статус подмодуля в основном репозитории.
    public var nestedContainers: Set<String>
    /// Шумовые файлы в корне служебного каталога.
    public var noiseRootFiles: Set<String>
    /// Шумовые имена файлов на любой глубине: по префиксу и суффиксу.
    public var noiseNamePrefixes: [String]
    public var noiseNameSuffixes: [String]

    public init(
        directories: [String], nestedMarker: String? = nil, noiseSubdirectories: Set<String> = [],
        nestedContainers: Set<String> = [], noiseRootFiles: Set<String> = [], noiseNamePrefixes: [String] = [], noiseNameSuffixes: [String] = []
    ) {
        self.directories = directories
        self.nestedMarker = nestedMarker
        self.noiseSubdirectories = noiseSubdirectories
        self.nestedContainers = nestedContainers
        self.noiseRootFiles = noiseRootFiles
        self.noiseNamePrefixes = noiseNamePrefixes
        self.noiseNameSuffixes = noiseNameSuffixes
    }

    /// Значим ли файл служебного каталога (`relative` — путь от этого каталога).
    public func isSignificant(_ relative: String) -> Bool {
        if relative.isEmpty { return true }
        let components = relative.split(separator: "/").map(String.init)
        let name = components.last ?? relative
        if let first = components.first, nestedContainers.contains(first) {
            if components.dropFirst().contains(where: noiseSubdirectories.contains) { return false }
            if noiseRootFiles.contains(name) { return false }
        } else {
            if let first = components.first, noiseSubdirectories.contains(first) { return false }
            if components.count == 1, noiseRootFiles.contains(name) { return false }
        }
        if noiseNamePrefixes.contains(where: name.hasPrefix) { return false }
        if noiseNameSuffixes.contains(where: name.hasSuffix) { return false }
        return true
    }
}

/// Раскладка служебных каталогов репозитория.
public protocol MetadataLayoutReading: Sendable {
    func metadataLayout() async throws -> MetadataLayout
}

/// Чтение содержимого файлов на диске (сверка открытых файлов с внешними изменениями).
public protocol FileContentReading: Sendable {
    /// Байты файла; `nil`, если файла нет.
    func contents(atPath path: String) async throws -> [UInt8]?
}
