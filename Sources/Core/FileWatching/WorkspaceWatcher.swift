/// Наблюдатель открытого репозитория: события файловой системы → обновление модели
/// `Repository`, открытых файлов и подписчиков (дерево проекта, панели).
///
/// Склейка частых изменений в два слоя: реализация `FileSystemWatching` доставляет пачки
/// с задержкой, а пока обрабатывается одна пачка (проверка игнорирования, чтение статуса),
/// новые события копятся и уходят следующей одной пачкой. Поэтому сотни изменённых файлов
/// дают одно-два обновления, а не сотни.
///
/// Циклов от собственных записей нет: чтение статуса не пишет в репозиторий, служебный шум
/// отсеивается по `MetadataLayout`, а запись открытого файла самим приложением сверяется
/// по содержимому в `OpenFilesMonitor`.
@MainActor
public final class WorkspaceWatcher {
    public let root: RepositoryRoot

    private let watching: any FileSystemWatching
    private let ignore: any IgnoreChecking
    private let layout: any MetadataLayoutReading
    private let repository: Repository?
    private let openFiles: OpenFilesMonitor?

    private var pending: [FileSystemEvent] = []
    private var classifier: FileEventClassifier?
    private var consumer: Task<Void, Never>?
    /// Идущий запуск: параллельный `start()` дожидается его результата.
    private var starting: Task<Void, Error>?
    private var processor: Task<Void, Never>?
    /// Поколение наблюдения: `stop()` делает задачи прежнего поколения безвредными, даже
    /// если они ещё не завершились.
    private var generation = 0
    private var subscribers: [Int: AsyncStream<WorkspaceChange>.Continuation] = [:]
    private var nextSubscriber = 0

    /// Сколько пачек обработано (диагностика).
    private(set) var processedBatches = 0

    public init(
        root: RepositoryRoot, watching: any FileSystemWatching, ignore: any IgnoreChecking,
        layout: any MetadataLayoutReading, repository: Repository? = nil, openFiles: OpenFilesMonitor? = nil
    ) {
        self.root = root
        self.watching = watching
        self.ignore = ignore
        self.layout = layout
        self.repository = repository
        self.openFiles = openFiles
    }

    public var isRunning: Bool { consumer != nil }

    /// Начать наблюдение. Повторный вызов ничего не делает. Возвращает управление, когда
    /// наблюдение запущено; не удалось прочитать раскладку репозитория — ошибка, наблюдение
    /// не запущено (без неё не отличить служебный шум от изменений).
    public func start() async throws {
        if let starting { return try await starting.value }
        guard consumer == nil else { return }
        let task = Task { try await self.launch() }
        starting = task
        defer { if starting == task { starting = nil } }
        try await task.value
    }

    private func launch() async throws {
        let started = generation
        let layout = try await self.layout.metadataLayout()
        guard generation == started else { return }  // stop() во время подготовки
        let classifier = FileEventClassifier(root: root.path, layout: layout)
        self.classifier = classifier
        let stream = watching.events(under: [classifier.root] + classifier.directoriesOutsideRoot)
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
        starting = nil
        consumer?.cancel()
        consumer = nil
        processor?.cancel()
        processor = nil
        pending.removeAll()
        classifier = nil
        for continuation in subscribers.values { continuation.finish() }
        subscribers.removeAll()
    }

    /// Изменения после проверки игнорирования; приходят после обновления `Repository`.
    /// Поток живёт до `stop()` или отмены потребителя.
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

    /// Поставить события в обработку; склеиваются с ещё не обработанными.
    func enqueue(_ events: [FileSystemEvent]) {
        guard !events.isEmpty, classifier != nil else { return }
        pending.append(contentsOf: events)
        guard processor == nil else { return }
        let current = generation
        processor = Task { [weak self] in
            await self?.drain(current)
        }
    }

    /// Дождаться обработки всего накопленного.
    func idle() async {
        while let running = processor { await running.value }
    }

    private func drain(_ current: Int) async {
        while !pending.isEmpty, !Task.isCancelled, generation == current {
            let batch = pending
            pending.removeAll()
            await process(batch, generation: current)
            processedBatches += 1
        }
        if generation == current { processor = nil }
    }

    private func process(_ events: [FileSystemEvent], generation current: Int) async {
        guard let classifier else { return }
        let classified = classifier.classify(events)
        // Открытые файлы сверяются и при игнорируемых путях: пользователь мог открыть,
        // например, локальный конфиг из .gitignore. Каталоги — для переименования и
        // удаления каталога целиком (событие только о нём, не о файлах внутри).
        if let openFiles {
            await openFiles.process(changed: classified.paths, rescanAll: classified.requiresRescan)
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
        guard !change.isEmpty, generation == current else { return }
        await repository?.refresh()
        guard generation == current else { return }
        for continuation in subscribers.values { continuation.yield(change) }
    }
}
