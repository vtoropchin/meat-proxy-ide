import Observation

/// Отпечаток содержимого файла: длина и FNV-1a 64. Хранится вместо копии байтов.
public struct ContentFingerprint: Hashable, Sendable {
    public let count: Int
    public let hash: UInt64

    public init(_ bytes: [UInt8]) {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in bytes {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01b3
        }
        self.count = bytes.count
        self.hash = hash
    }
}

/// Внешнее изменение открытого файла с несохранёнными правками: пользователь выбирает,
/// перезагрузить файл с диска или оставить свою версию.
public struct OpenFileConflict: Identifiable, Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case modified
        case deleted
    }

    public var id: RepoPath { path }
    public let path: RepoPath
    public let kind: Kind

    public init(path: RepoPath, kind: Kind) {
        self.path = path
        self.kind = kind
    }
}

/// Выбор пользователя по конфликту.
public enum ConflictResolution: Sendable {
    /// Отбросить свои правки и взять версию с диска.
    case reload
    /// Оставить свою версию; при сохранении она перезапишет диск.
    case keepMine
}

/// Указание редактору по открытому файлу.
public enum OpenFileUpdate: Equatable, Sendable {
    /// Заменить содержимое буфера версией с диска.
    case reload(RepoPath, [UInt8])
    /// Файл удалён с диска.
    case deleted(RepoPath)
}

/// Открытые в редакторе файлы и их сверка с диском.
///
/// Редактор сообщает, что открыл файл (`track`), что в буфере есть несохранённые правки
/// (`setUnsavedChanges`) и что сохранил его (`didSave`). Внешнее изменение без правок —
/// указание `reload` в `updates()`; с правками — `OpenFileConflict` в `conflicts` до выбора
/// пользователя (`resolve`).
///
/// Запись самим приложением не считается внешним изменением: события сверяются по
/// содержимому, а `didSave` запоминает отпечаток записанных байтов.
@MainActor
@Observable
public final class OpenFilesMonitor {
    public let root: RepositoryRoot
    /// Нерешённые конфликты, по порядку появления.
    public private(set) var conflicts: [OpenFileConflict] = []

    @ObservationIgnored private let reader: any FileContentReading
    @ObservationIgnored private var files: [RepoPath: TrackedFile] = [:]
    @ObservationIgnored private var subscribers: [Int: AsyncStream<OpenFileUpdate>.Continuation] = [:]
    @ObservationIgnored private var nextSubscriber = 0
    @ObservationIgnored private var nextVersion = 0

    private struct TrackedFile {
        /// Меняется при каждом изменении согласованной версии (открытие, сохранение, решение,
        /// применённое чтение): чтение с диска, начатое до изменения, устарело.
        var version: Int
        /// Отпечаток версии на диске, с которой согласован буфер; `nil` — файла нет.
        var known: ContentFingerprint?
        var hasUnsavedChanges = false
        /// Версия с диска, ожидающая решения по конфликту; `nil` при удалении.
        var pending: [UInt8]?
    }

    public init(root: RepositoryRoot, reader: any FileContentReading) {
        self.root = root
        self.reader = reader
    }

    public var trackedPaths: Set<RepoPath> { Set(files.keys) }

    /// Файл изменён на диске, а во вкладке есть правки: записывать его нельзя, пока
    /// пользователь не выбрал версию.
    public func isAwaitingResolution(_ path: RepoPath) -> Bool {
        conflicts.contains { $0.path == path }
    }

    /// Файл открыт; `diskContent` — прочитанная с диска версия (`nil` — нового файла ещё нет).
    public func track(_ path: RepoPath, diskContent: [UInt8]?) {
        files[path] = TrackedFile(version: bumpVersion(), known: diskContent.map(ContentFingerprint.init))
        conflicts.removeAll { $0.path == path }
    }

    /// Файл закрыт.
    public func untrack(_ path: RepoPath) {
        files[path] = nil
        conflicts.removeAll { $0.path == path }
    }

    /// Открытый файл перемещён или переименован приложением: сверка продолжается по новому пути
    /// с той же согласованной версией и признаком правок. Начатое чтение старого пути устаревает;
    /// «удалён», замеченное до переноса, снимается.
    public func retrack(from source: RepoPath, to destination: RepoPath) {
        guard var file = files.removeValue(forKey: source) else { return }
        file.version = bumpVersion()
        files[destination] = file
        conflicts = conflicts.compactMap { conflict in
            guard conflict.path == source else { return conflict.path == destination ? nil : conflict }
            return conflict.kind == .deleted ? nil : OpenFileConflict(path: destination, kind: conflict.kind)
        }
    }

    public func setUnsavedChanges(_ value: Bool, for path: RepoPath) {
        files[path]?.hasUnsavedChanges = value
    }

    /// Приложение записало `content` в файл. Вызывать до или сразу после записи: событие
    /// файловой системы о ней придёт позже и совпадёт по отпечатку.
    public func didSave(_ path: RepoPath, content: [UInt8]) {
        guard files[path] != nil else { return }
        files[path]?.version = bumpVersion()
        files[path]?.known = ContentFingerprint(content)
        files[path]?.hasUnsavedChanges = false
        files[path]?.pending = nil
        conflicts.removeAll { $0.path == path }
    }

    /// Указания редактору. Поток живёт до отмены потребителя.
    public func updates() -> AsyncStream<OpenFileUpdate> {
        let (stream, continuation) = AsyncStream.makeStream(of: OpenFileUpdate.self, bufferingPolicy: .unbounded)
        let id = nextSubscriber
        nextSubscriber += 1
        subscribers[id] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { @MainActor in self?.subscribers[id] = nil }
        }
        return stream
    }

    /// Решение пользователя по конфликту `path`.
    public func resolve(_ path: RepoPath, _ resolution: ConflictResolution) {
        guard let index = conflicts.firstIndex(where: { $0.path == path }), var file = files[path] else { return }
        let conflict = conflicts.remove(at: index)
        let disk = file.pending
        file.pending = nil
        file.version = bumpVersion()
        file.known = disk.map(ContentFingerprint.init)
        switch resolution {
        case .reload:
            file.hasUnsavedChanges = false
            switch conflict.kind {
            case .modified: publish(.reload(path, disk ?? []))
            case .deleted: publish(.deleted(path))
            }
        case .keepMine:
            break
        }
        files[path] = file
    }

    /// Сверить с диском открытые файлы из `changed` (или все при `rescanAll`). Путь с `/`
    /// на конце — каталог: сверяются все открытые файлы внутри него (переименование или
    /// удаление каталога сообщает только о нём).
    public func process(changed: Set<RepoPath>, rescanAll: Bool) async {
        let directories = changed.map(\.rawValue).filter { $0.hasSuffix("/") }
        let candidates = files.keys.filter { path in
            rescanAll || changed.contains(path) || directories.contains { path.rawValue.hasPrefix($0) }
        }
        for path in candidates.sorted() {
            guard let version = files[path]?.version else { continue }
            let disk: [UInt8]?
            do {
                disk = try await reader.contents(atPath: absolutePath(path))
            } catch {
                continue  // не прочитался (права, гонка с записью) — сверим при следующем событии
            }
            apply(disk: disk, for: path, readAt: version)
        }
    }

    private func apply(disk: [UInt8]?, for path: RepoPath, readAt version: Int) {
        // Файл могли закрыть, сохранить или сверить заново, пока шло чтение: прочитанное
        // устарело, а о более поздней записи придёт своё событие.
        guard var file = files[path], file.version == version else { return }
        let fingerprint = disk.map(ContentFingerprint.init)
        guard fingerprint != file.known else {
            // Своя запись или пустое касание; диск вернулся к согласованной версии — конфликта нет.
            if file.pending != nil || conflicts.contains(where: { $0.path == path }) {
                file.pending = nil
                files[path] = file
                conflicts.removeAll { $0.path == path }
            }
            return
        }
        if file.hasUnsavedChanges {
            file.pending = disk
            file.version = bumpVersion()
            files[path] = file
            let conflict = OpenFileConflict(path: path, kind: disk == nil ? .deleted : .modified)
            if let index = conflicts.firstIndex(where: { $0.path == path }) {
                conflicts[index] = conflict
            } else {
                conflicts.append(conflict)
            }
            return
        }
        file.known = fingerprint
        file.version = bumpVersion()
        files[path] = file
        if let disk {
            publish(.reload(path, disk))
        } else {
            publish(.deleted(path))
        }
    }

    private func bumpVersion() -> Int {
        nextVersion += 1
        return nextVersion
    }

    private func publish(_ update: OpenFileUpdate) {
        for continuation in subscribers.values { continuation.yield(update) }
    }

    private func absolutePath(_ path: RepoPath) -> String {
        root.path.hasSuffix("/") ? root.path + path.rawValue : root.path + "/" + path.rawValue
    }
}
