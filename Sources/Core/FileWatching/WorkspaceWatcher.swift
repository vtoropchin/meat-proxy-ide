/// Наблюдатель открытого репозитория: события файловой системы → обновление модели
/// `Repository`, открытых файлов и подписчиков (дерево проекта, панели).
///
/// Склейка частых изменений в два слоя: реализация `FileSystemWatching` доставляет пачки
/// с задержкой, а пока обрабатывается одна пачка (проверка .gitignore, чтение статуса),
/// новые события копятся и уходят следующей одной пачкой. Поэтому сотни изменённых файлов
/// дают одно-два обновления, а не сотни.
///
/// Циклов от собственных записей нет: чтение статуса не пишет в репозиторий
/// (`--no-optional-locks`), служебный шум git отсеивает `FileEventClassifier`, а запись
/// открытого файла самим приложением сверяется по содержимому в `OpenFilesMonitor`.
@MainActor
public final class WorkspaceWatcher {
    public let root: RepositoryRoot

    private let watching: any FileSystemWatching
    private let ignore: any IgnoreChecking
    private let repository: Repository?
    private let openFiles: OpenFilesMonitor?

    private var pending: [FileSystemEvent] = []
    private var classifier: FileEventClassifier
    private var consumer: Task<Void, Never>?
    private var processor: Task<Void, Never>?
    /// Поколение наблюдения/обработчика: `stop()` делает задачи прежнего поколения
    /// безвредными, даже если они ещё не завершились.
    private var generation = 0
    private var subscribers: [Int: AsyncStream<WorkspaceChange>.Continuation] = [:]
    private var nextSubscriber = 0

    /// Сколько пачек обработано (для диагностики и тестов).
    public private(set) var processedBatches = 0

    public init(
        root: RepositoryRoot, watching: any FileSystemWatching, ignore: any IgnoreChecking,
        repository: Repository? = nil, openFiles: OpenFilesMonitor? = nil
    ) {
        self.root = root
        self.watching = watching
        self.ignore = ignore
        self.repository = repository
        self.openFiles = openFiles
        self.classifier = FileEventClassifier(root: root.path)
    }

    /// Начать наблюдение. Повторный вызов ничего не делает. Возвращает управление, когда
    /// наблюдение запущено (служебные каталоги git определены).
    public func start() async {
        guard consumer == nil else { return }
        // Отметка до await: параллельный второй start не запустит второе наблюдение.
        consumer = Task {}
        let started = generation
        let directories = (try? await ignore.metadataDirectories()) ?? []
        guard generation == started else { return }  // stop() во время подготовки
        classifier = FileEventClassifier(root: root.path, metadataDirectories: directories)
        // Служебные каталоги вне рабочего дерева (связанный worktree) наблюдаются отдельно.
        let outside = classifier.metadataDirectories.filter { FileEventClassifier.relative($0, to: classifier.root) == nil }
        let stream = watching.events(under: [classifier.root] + outside)
        consumer = Task { [weak self] in
            for await batch in stream {
                guard let self, self.generation == started else { return }
                self.enqueue(batch)
            }
        }
    }

    /// Остановить наблюдение и завершить потоки подписчиков.
    public func stop() {
        generation += 1
        consumer?.cancel()
        consumer = nil
        processor?.cancel()
        processor = nil
        pending.removeAll()
        for continuation in subscribers.values { continuation.finish() }
        subscribers.removeAll()
    }

    /// Изменения после проверки .gitignore. Поток живёт до `stop()` или отмены потребителя.
    public func changes() -> AsyncStream<WorkspaceChange> {
        let (stream, continuation) = AsyncStream.makeStream(of: WorkspaceChange.self, bufferingPolicy: .unbounded)
        let id = nextSubscriber
        nextSubscriber += 1
        subscribers[id] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { @MainActor in self?.subscribers[id] = nil }
        }
        return stream
    }

    /// Обработать события сразу (тесты, ручное обновление). Склеивается с текущей пачкой.
    public func enqueue(_ events: [FileSystemEvent]) {
        guard !events.isEmpty else { return }
        pending.append(contentsOf: events)
        guard processor == nil else { return }
        let current = generation
        processor = Task { [weak self] in
            await self?.drain(current)
        }
    }

    /// Дождаться обработки всего накопленного (тесты).
    public func idle() async {
        while let running = processor { await running.value }
    }

    private func drain(_ current: Int) async {
        while !pending.isEmpty, !Task.isCancelled, generation == current {
            let batch = pending
            pending.removeAll()
            await process(batch)
            processedBatches += 1
        }
        if generation == current { processor = nil }
    }

    private func process(_ events: [FileSystemEvent]) async {
        let classified = classifier.classify(events)
        // Открытые файлы сверяются и при игнорируемых путях: пользователь мог открыть,
        // например, локальный конфиг из .gitignore.
        if let openFiles {
            let files = Set(classified.paths.filter { !$0.rawValue.hasSuffix("/") })
            await openFiles.process(changed: files, rescanAll: classified.requiresRescan)
        }
        var visible = classified.paths
        if !visible.isEmpty {
            do {
                visible.subtract(try await ignore.ignoredPaths(Array(visible)))
            } catch {
                // Не удалось проверить правила — лишнее обновление безопаснее пропущенного.
            }
        }
        let change = WorkspaceChange(
            paths: visible, gitMetadataChanged: classified.gitMetadataChanged,
            requiresRescan: classified.requiresRescan)
        guard !change.isEmpty, !Task.isCancelled else { return }
        for continuation in subscribers.values { continuation.yield(change) }
        await repository?.refresh()
    }
}
