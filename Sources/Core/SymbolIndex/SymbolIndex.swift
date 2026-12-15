import Observation

/// Результат Go to Declaration.
public struct SymbolLookup: Equatable, Sendable {
    /// Слово под курсором.
    public var word: SymbolWord
    /// Вхождение под курсором, если индекс его знает.
    public var origin: SymbolOccurrence?
    /// Кандидаты определений по D3: отранжированы. Если курсор на определении, здесь оно само.
    public var declarations: [SymbolOccurrence]
    /// Курсор на определении: вместо перехода показать использования (`usages(of:)`).
    public var showUsages: Bool

    public init(word: SymbolWord, origin: SymbolOccurrence?, declarations: [SymbolOccurrence], showUsages: Bool) {
        self.word = word
        self.origin = origin
        self.declarations = declarations
        self.showUsages = showUsages
    }
}

/// Индекс символов проекта: фоновая индексация файлов репозитория, сверка с диском,
/// обновление по `WorkspaceChange`, запросы для Go to Declaration / Find Usages / Go to Symbol.
///
/// Одно на окно проекта. Индекс в памяти не держится — только хранилище (порт) и счётчики.
/// Запросы работают во время индексации на частичном индексе. Несохранённые правки не
/// индексируются: сохранённые попадают в индекс по `WorkspaceChange`.
@MainActor
@Observable
public final class SymbolIndex {
    public static let batchSize = 200
    public static let parallelism = 2
    /// Пачка закрывается досрочно, когда накопила столько вхождений: результаты ждут записи в памяти
    /// (бюджет D8), а у файла в 1 МБ их десятки тысяч.
    public nonisolated static let maxBatchOccurrences = 20_000
    public static let maxFileBytes = 1 << 20
    public static let maxLineLength = 10_000
    public static let defaultChangeDelay: Duration = .milliseconds(300)

    public private(set) var state: SymbolIndexState = .idle
    /// Растёт с каждой записью в индекс: вью могут перезапросить результаты.
    public private(set) var revision = 0

    @ObservationIgnored private let root: RepositoryRoot
    @ObservationIgnored private let files: any ProjectFileListing
    @ObservationIgnored private let stat: any SourceFileStatting
    @ObservationIgnored private let reader: any TextFileAccess
    @ObservationIgnored private let extractor: any SymbolExtracting
    @ObservationIgnored private let opener: any SymbolIndexStoreOpening
    @ObservationIgnored private let changes: @MainActor () -> AsyncStream<WorkspaceChange>
    @ObservationIgnored private let sleep: @Sendable (Duration) async throws -> Void
    @ObservationIgnored private let changeDelay: Duration

    @ObservationIgnored private var store: (any SymbolIndexStoring)?
    @ObservationIgnored private var runTask: Task<Void, Never>?
    @ObservationIgnored private var changeTask: Task<Void, Never>?
    @ObservationIgnored private var processTask: Task<Void, Never>?
    @ObservationIgnored private var pendingPaths: Set<RepoPath> = []
    @ObservationIgnored private var pendingRescan = false
    @ObservationIgnored private var generation = 0

    /// - Parameters:
    ///   - changes: поток изменений рабочего дерева (`WorkspaceWatcher.changes`); вызывается в `start()` и
    ///     заново в `rebuild()`.
    ///   - sleep: пауза склейки пачек изменений; в тестах — мгновенная.
    public init(
        root: RepositoryRoot, files: any ProjectFileListing, stat: any SourceFileStatting, reader: any TextFileAccess,
        extractor: any SymbolExtracting, store: any SymbolIndexStoreOpening,
        changes: @escaping @MainActor () -> AsyncStream<WorkspaceChange> = { AsyncStream { $0.finish() } },
        changeDelay: Duration = SymbolIndex.defaultChangeDelay,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.root = root
        self.files = files
        self.stat = stat
        self.reader = reader
        self.extractor = extractor
        self.opener = store
        self.changes = changes
        self.changeDelay = changeDelay
        self.sleep = sleep
    }

    public var isRunning: Bool { runTask != nil }

    // MARK: - Жизненный цикл

    /// Открыть хранилище, сверить его с диском и индексировать отличия в фоне; затем следить
    /// за изменениями. Возвращает управление сразу. Повторный вызов ничего не делает.
    public func start() {
        guard runTask == nil else { return }
        changeTask?.cancel()
        generation += 1
        let current = generation
        state = .indexing(done: 0, total: 0)
        let stream = changes()
        changeTask = Task { [weak self] in
            for await change in stream {
                guard let self, self.generation == current else { return }
                self.enqueue(change)
            }
        }
        runTask = Task { [weak self] in
            await self?.bootstrap(generation: current)
        }
    }

    /// Остановить индексацию и закрыть хранилище. Запросы после остановки пусты.
    public func stop() {
        generation += 1
        runTask?.cancel()
        changeTask?.cancel()
        processTask?.cancel()
        let pending = [runTask, processTask].compactMap { $0 }
        runTask = nil
        changeTask = nil
        processTask = nil
        pendingPaths = []
        pendingRescan = false
        let closing = store
        store = nil
        state = .idle
        Task { // Дождаться отменённых задач, затем закрыть БД.
            for task in pending { await task.value }
            await closing?.close()
        }
    }

    /// Стереть индекс и построить заново (Navigate ▸ Rebuild Symbol Index).
    public func rebuild() {
        guard runTask != nil, store != nil else {
            if runTask == nil { start() }
            return
        }
        pendingPaths = []
        pendingRescan = false
        processTask?.cancel()
        let previousRun = runTask
        let previousProcess = processTask
        processTask = nil
        generation += 1
        let current = generation
        state = .indexing(done: 0, total: 0)
        runTask = Task { [weak self] in
            previousRun?.cancel()
            await previousRun?.value
            await previousProcess?.value
            guard let self, self.generation == current, let store = self.store else { return }
            do {
                try await store.removeAll()
                await self.reconcile(store: store, generation: current)
            } catch {
                if self.generation == current { self.state = .failed(Self.describe(error)) }
            }
        }
        // Поток изменений прежнего поколения следит за generation: пересоздаём подписку.
        changeTask?.cancel()
        let stream = changes()
        changeTask = Task { [weak self] in
            for await change in stream {
                guard let self, self.generation == current else { return }
                self.enqueue(change)
            }
        }
    }

    /// Дождаться окончания текущей индексации и обработки накопленных изменений.
    public func settled() async {
        while true {
            if let run = runTask { await run.value }
            if let process = processTask {
                await process.value
                continue
            }
            return
        }
    }

    private func bootstrap(generation current: Int) async {
        do {
            let store = try await opener.openStore(for: root)
            guard generation == current, !Task.isCancelled else {
                await store.close()
                return
            }
            self.store = store
            await reconcile(store: store, generation: current)
        } catch {
            if generation == current {
                state = .failed(Self.describe(error))
                // Хранилища нет: `start()`/`rebuild()` должны уметь начать заново.
                runTask = nil
                changeTask?.cancel()
                changeTask = nil
            }
        }
    }

    // MARK: - Сверка и индексация

    /// Сверка отпечатков: новые и изменённые файлы индексируются пачками, удалённые стираются.
    private func reconcile(store: any SymbolIndexStoring, generation current: Int) async {
        do {
            let listed = try await files.projectFiles().filter { extractor.supports($0) }
            let known = try await store.fingerprints()
            let listedSet = Set(listed)
            let removed = known.keys.filter { !listedSet.contains($0) }
            if !removed.isEmpty {
                try await store.remove(Array(removed))
                revision += 1
            }
            var stale: [RepoPath] = []
            for path in listed {
                guard !Task.isCancelled else { return }
                if let actual = await stat.fingerprint(of: path) {
                    if known[path] != actual { stale.append(path) }
                } else if known[path] != nil {
                    try await store.remove([path])
                    revision += 1
                }
            }
            guard generation == current, !Task.isCancelled else { return }
            try await index(stale, store: store, generation: current)
        } catch is CancellationError {
            return
        } catch {
            if generation == current { state = .failed(Self.describe(error)) }
        }
    }

    private func index(_ paths: [RepoPath], store: any SymbolIndexStoring, generation current: Int) async throws {
        let total = paths.count
        var done = 0
        if total == 0 {
            state = .ready
            return
        }
        state = .indexing(done: 0, total: total)
        var cursor = 0
        while cursor < total {
            let batch = Array(paths[cursor ..< min(cursor + Self.batchSize, total)])
            let (updates, rest) = await Self.extract(
                batch, stat: stat, reader: reader, extractor: extractor, parallelism: Self.parallelism)
            guard generation == current, !Task.isCancelled else { return }
            try await store.replace(updates)
            let processed = batch.dropLast(rest.count)
            let missing = Set(processed).subtracting(updates.map(\.path))
            if !missing.isEmpty { try await store.remove(Array(missing)) }
            cursor += processed.count
            done += processed.count
            revision += 1
            state = .indexing(done: done, total: total)
            await Task.yield()
        }
        guard generation == current else { return }
        state = .ready
    }

    /// Прочитать и разобрать файлы пачки, не больше `parallelism` одновременно. Файл, которого
    /// нет, в результат не попадает.
    @concurrent
    private static func extract(
        _ paths: [RepoPath], stat: any SourceFileStatting, reader: any TextFileAccess,
        extractor: any SymbolExtracting, parallelism: Int
    ) async -> (updates: [SymbolFileUpdate], rest: [RepoPath]) {
        await withTaskGroup(of: SymbolFileUpdate?.self) { group in
            var updates: [SymbolFileUpdate] = []
            var occurrences = 0
            var next = 0
            func add() -> Bool {
                guard next < paths.count else { return false }
                let path = paths[next]
                next += 1
                group.addTask {
                    await Self.extractOne(path, stat: stat, reader: reader, extractor: extractor)
                }
                return true
            }
            for _ in 0 ..< parallelism { if !add() { break } }
            while let result = await group.next() {
                if let result {
                    updates.append(result)
                    occurrences += result.occurrences.count
                }
                if Task.isCancelled {
                    group.cancelAll()
                } else if occurrences < maxBatchOccurrences {
                    _ = add()
                }
            }
            return (updates, Array(paths[next...]))
        }
    }

    private static func extractOne(
        _ path: RepoPath, stat: any SourceFileStatting, reader: any TextFileAccess, extractor: any SymbolExtracting
    ) async -> SymbolFileUpdate? {
        guard let fingerprint = await stat.fingerprint(of: path) else { return nil }
        func empty() -> SymbolFileUpdate { SymbolFileUpdate(path: path, fingerprint: fingerprint, occurrences: []) }
        guard fingerprint.size <= maxFileBytes else { return empty() }
        // Ошибка чтения (права, файл пишется другим процессом) — не записывать отпечаток: файл попробуют снова.
        guard let read = try? await reader.read(path, maxBytes: maxFileBytes) else { return nil }
        guard case .content(let bytes) = read else { return empty() }
        guard case .text(let text, _, _) = TextDecodingPolicy.default.decode(bytes),
            !hasLongLine(bytes, limit: maxLineLength)
        else { return empty() }
        let occurrences = await extractor.occurrences(in: text, path: path)
        return SymbolFileUpdate(path: path, fingerprint: fingerprint, occurrences: occurrences)
    }

    /// Строка длиннее `limit` символов (считаем байты: верхняя оценка) — минифицированный файл.
    static func hasLongLine(_ bytes: [UInt8], limit: Int) -> Bool {
        var run = 0
        for byte in bytes {
            if byte == 0x0A { run = 0 } else {
                run += 1
                if run > limit * 4 { return true }
            }
        }
        // Точный подсчёт для файлов, где байтовая оценка спорная.
        guard bytes.count > limit else { return false }
        var characters = 0
        for byte in bytes {
            if byte == 0x0A { characters = 0; continue }
            if byte & 0xC0 != 0x80 { characters += 1 }
            if characters > limit { return true }
        }
        return false
    }

    // MARK: - Изменения

    private func enqueue(_ change: WorkspaceChange) {
        guard runTask != nil, !change.isEmpty, !change.paths.isEmpty || change.requiresRescan else { return }
        if change.requiresRescan { pendingRescan = true }
        pendingPaths.formUnion(change.paths)
        guard processTask == nil else { return }
        let current = generation
        processTask = Task { [weak self] in
            await self?.processPending(generation: current)
        }
    }

    private func processPending(generation current: Int) async {
        defer { if generation == current { processTask = nil } }
        while generation == current, !Task.isCancelled, pendingRescan || !pendingPaths.isEmpty {
            do { try await sleep(changeDelay) } catch { return }
            // Первая индексация ещё идёт — изменения подхватит её сверка или следующий проход.
            if let run = runTask { await run.value }
            guard generation == current, let store else { return }
            var rescan = pendingRescan
            if case .failed = state { rescan = true }  // прошлая сверка оборвалась: индекс неполный
            let paths = pendingPaths
            pendingRescan = false
            pendingPaths = []
            if rescan {
                await reconcile(store: store, generation: current)
            } else {
                await apply(paths: paths, store: store, generation: current)
            }
        }
    }

    /// Обновить отдельные файлы: изменённые переиндексируются, исчезнувшие удаляются.
    /// Каталоги (путь с `/` на конце) раскрываются через список файлов проекта.
    func apply(paths: Set<RepoPath>, store: any SymbolIndexStoring, generation current: Int) async {
        do {
            var candidates: Set<RepoPath> = []
            var directories: [String] = []
            for path in paths {
                if path.rawValue.hasSuffix("/") { directories.append(path.rawValue) } else { candidates.insert(path) }
            }
            let listed = try await files.projectFiles()
            let listedNow = Set(listed)
            let known = try await store.fingerprints()
            if !directories.isEmpty {
                for path in listed where directories.contains(where: { path.rawValue.hasPrefix($0) }) {
                    candidates.insert(path)
                }
                // Удалённые каталоги: проиндексированные файлы под ними.
                for path in known.keys where directories.contains(where: { path.rawValue.hasPrefix($0) }) {
                    candidates.insert(path)
                }
            }
            var gone: [RepoPath] = []
            var changed: [RepoPath] = []
            for path in candidates.sorted() where extractor.supports(path) {
                let fingerprint = listedNow.contains(path) ? await stat.fingerprint(of: path) : nil
                if let fingerprint {
                    if known[path] != fingerprint { changed.append(path) }
                } else if known[path] != nil {
                    gone.append(path)
                }
            }
            guard generation == current, !Task.isCancelled else { return }
            if !gone.isEmpty {
                try await store.remove(gone)
                revision += 1
            }
            if !changed.isEmpty { try await index(changed, store: store, generation: current) }
            else if !state.isIndexing { state = .ready }
        } catch is CancellationError {
            return
        } catch {
            if generation == current { state = .failed(Self.describe(error)) }
        }
    }

    // MARK: - Запросы

    /// Go to Declaration (⌘B): что под курсором и куда идти. `text` — текущий текст файла
    /// (в том числе несохранённый): вхождения текущего файла берутся из него, а не из индекса.
    public func declarations(in path: RepoPath, text: String, utf16Offset: Int) async -> SymbolLookup? {
        guard let word = SymbolAtPosition.word(in: text, utf16Offset: utf16Offset) else { return nil }
        let fileOccurrences = extractor.supports(path) ? await extractor.occurrences(in: text, path: path) : []
        let origin = fileOccurrences
            .filter { $0.name == word.name && $0.line == word.line && $0.column <= word.column
                && word.column < $0.column + max($0.length, 1) }
            .min { $0.length < $1.length }
        guard let origin else {
            // Индекс не знает вхождения (язык без индекса или текст изменён): по имени, любые виды.
            let found = await definitions(named: word.name, kinds: nil, path: path, current: fileOccurrences)
            return SymbolLookup(
                word: word, origin: nil, declarations: SymbolRanking.rank(found, from: nil, originPath: path),
                showUsages: false)
        }
        if origin.isLocal || origin.kind == .variable {
            let local = Self.localDefinitions(for: origin, in: fileOccurrences)
            return SymbolLookup(
                word: word, origin: origin, declarations: local, showUsages: origin.role == .definition)
        }
        if origin.role == .definition {
            return SymbolLookup(word: word, origin: origin, declarations: [origin], showUsages: true)
        }
        let found = await definitions(
            named: word.name, kinds: origin.kind.declarationKinds, path: path, current: fileOccurrences)
        return SymbolLookup(
            word: word, origin: origin, declarations: SymbolRanking.rank(found, from: origin, originPath: path),
            showUsages: false)
    }

    /// Использования определения (Find Usages, ⌥F7). Локальная переменная — вхождения в её области
    /// в файле `fileText` (текст файла определения; индекс локальные не отдаёт).
    public func usages(of definition: SymbolOccurrence, fileText: String? = nil) async -> [SymbolOccurrence] {
        if definition.isLocal || definition.kind == .variable {
            let text: String? = fileText
            guard let text, extractor.supports(definition.path) else { return [] }
            let all = await extractor.occurrences(in: text, path: definition.path)
            return Self.localUsages(of: definition, in: all)
        }
        let found = (try? await store?.references(named: definition.name, kinds: definition.kind.usageKinds)) ?? []
        return found.sorted { ($0.path, $0.line, $0.column) < ($1.path, $1.line, $1.column) }
    }

    /// Go to Symbol (⌥⌘O): определения по имени, лучшие первыми.
    public func searchSymbols(_ query: String, limit: Int = 100) async -> [SymbolMatch] {
        guard let store else { return [] }
        let pool = max(limit * 5, 500)
        guard let candidates = try? await store.searchDefinitions(matching: query, limit: pool) else { return [] }
        var matches: [SymbolMatch] = []
        for symbol in candidates {
            guard let scored = SymbolSearchScoring.match(name: symbol.name, query: query) else { continue }
            matches.append(SymbolMatch(symbol: symbol, score: scored.score, matchedOffsets: scored.offsets))
        }
        matches.sort {
            if $0.score != $1.score { return $0.score > $1.score }
            if $0.symbol.name != $1.symbol.name { return $0.symbol.name < $1.symbol.name }
            return ($0.symbol.path, $0.symbol.line) < ($1.symbol.path, $1.symbol.line)
        }
        return Array(matches.prefix(max(limit, 0)))
    }

    /// Определения из хранилища; для текущего файла — из переданного текста (индекс может отставать
    /// от несохранённых правок).
    private func definitions(
        named name: String, kinds: Set<SymbolKind>?, path: RepoPath, current: [SymbolOccurrence]
    ) async -> [SymbolOccurrence] {
        let stored = (try? await store?.definitions(named: name, kinds: kinds)) ?? []
        guard extractor.supports(path) else { return stored }
        let fromText = current.filter {
            $0.role == .definition && $0.name == name && !$0.isLocal && $0.kind != .variable
                && (kinds?.contains($0.kind) ?? true)
        }
        return stored.filter { $0.path != path } + fromText
    }

    // MARK: - Локальные переменные

    /// Определения переменной в области, охватывающей `origin`, самые внутренние первыми.
    static func localDefinitions(for origin: SymbolOccurrence, in all: [SymbolOccurrence]) -> [SymbolOccurrence] {
        let definitions = all.filter {
            $0.role == .definition && $0.kind == .variable && $0.name == origin.name
                && ($0.scopeLines.map { $0.contains(origin.line) } ?? true)
        }
        // Определение в области выше ссылки (или та же строка).
        let before = definitions.filter { ($0.line, $0.column) <= (origin.line, origin.column) }
        let pool = before.isEmpty ? definitions : before
        guard let best = pool.max(by: { Self.scopeSize($0) > Self.scopeSize($1) }) else { return [] }
        let innermost = Self.scopeSize(best)
        let sameScope = pool.filter { Self.scopeSize($0) == innermost }
        // Первое определение внутри области (D2: первое присваивание/параметр).
        return [sameScope.min { ($0.line, $0.column) < ($1.line, $1.column) }!]
    }

    private static func scopeSize(_ item: SymbolOccurrence) -> Int {
        item.scopeLines.map { $0.upperBound - $0.lowerBound } ?? Int.max
    }

    static func localUsages(of definition: SymbolOccurrence, in all: [SymbolOccurrence]) -> [SymbolOccurrence] {
        let scope = definition.scopeLines
        return all.filter { item in
            item.role == .reference && item.kind == .variable && item.name == definition.name
                && (scope?.contains(item.line) ?? true)
        }
    }

    private static func describe(_ error: Error) -> String {
        String(describing: error)
    }
}
