import Foundation
import Observation

/// Модель панели Find in Files (⌘⇧F): запрос, потоковые результаты по файлам, отмена.
///
/// Поиск идёт через порт `TextSearching` вне главного потока; модель только собирает пачки.
/// Новый запрос отменяет текущий: его поток закрывается, адаптер останавливает процесс,
/// запоздавшие пачки старого запроса отбрасываются. Совпадений больше `matchLimit` не
/// собирается: поиск останавливается и результат помечается обрезанным.
@MainActor
@Observable
public final class FindInFilesModel {
    public enum State: Equatable, Sendable {
        /// Ещё не искали или запрос пуст.
        case idle
        case searching
        case finished
        /// Остановлен пользователем: показано найденное до остановки.
        case stopped
        /// Поиск не выполнен до конца: найденное до ошибки остаётся.
        case failed(String)
    }

    /// Предел собираемых совпадений: больше UI всё равно не покажет с пользой.
    public static let matchLimit = 10_000

    /// Запрос, который редактирует панель. Поиск запускает `search()`.
    public var query = TextSearchQuery()

    public private(set) var state: State = .idle
    /// Файлы с совпадениями в порядке нахождения.
    public private(set) var files: [FileSearchMatches] = []
    public private(set) var matchCount = 0
    /// Совпадений больше `matchLimit`: показаны первые.
    public private(set) var isTruncated = false
    /// Запрос, результаты которого показаны.
    public private(set) var resultQuery: TextSearchQuery?

    private let searcher: any TextSearching
    private let matchLimit: Int
    private var task: Task<Void, Never>?
    private var generation = 0
    private var fileIndex: [RepoPath: Int] = [:]

    /// Не чаще этого результаты попадают в `files`: пачки копятся и выдаются разом, чтобы
    /// список не перестраивался на каждые 256 строк вывода.
    private let publishInterval: Duration
    private var pending: [TextSearchMatch] = []
    private var collected = 0
    private var lastPublish: ContinuousClock.Instant?
    private var flushTask: Task<Void, Never>?

    public init(
        searcher: any TextSearching, matchLimit: Int = FindInFilesModel.matchLimit,
        publishInterval: Duration = .milliseconds(100)
    ) {
        self.searcher = searcher
        self.matchLimit = matchLimit
        self.publishInterval = publishInterval
    }

    isolated deinit {
        task?.cancel()
        flushTask?.cancel()
    }

    public var isSearching: Bool { state == .searching }

    /// Искать `query`, отменив текущий поиск. Пустой запрос очищает результаты.
    public func search() {
        cancelTask()
        files = []
        fileIndex = [:]
        matchCount = 0
        collected = 0
        pending = []
        lastPublish = nil
        isTruncated = false
        let query = query
        guard !query.isEmpty else {
            resultQuery = nil
            state = .idle
            return
        }
        resultQuery = query
        // Поиск построчный: перевод строки в запросе не найдётся никогда.
        guard !query.pattern.contains(where: \.isNewline) else {
            state = .failed(String(localized: "Multi-line search is not supported", table: "Core", comment: "Find in Files error"))
            return
        }
        state = .searching
        let generation = generation
        let stream = searcher.search(query)
        task = Task { [weak self] in
            do {
                for try await batch in stream {
                    guard let self, self.generation == generation else { return }
                    let reachedLimit = self.collect(batch)
                    self.publishIfDue(generation)
                    if reachedLimit { break }
                }
                self?.finish(generation, .finished)
            } catch is CancellationError {
                // Отменён новым запросом или `cancel()`: состояние уже выставлено.
            } catch let error as TextSearchError {
                self?.finish(generation, .failed(error.message))
            } catch {
                self?.finish(generation, .failed(String(describing: error)))
            }
        }
    }

    /// Искать, только если запрос изменился с последнего поиска (ввод с задержкой: Enter
    /// уже запустил тот же запрос). Пустой запрос после непустого очищает результаты.
    public func searchIfChanged() {
        guard query != resultQuery else { return }
        if query.isEmpty, resultQuery == nil, state == .idle { return }
        search()
    }

    /// Остановить текущий поиск; найденное остаётся.
    public func cancel() {
        guard state == .searching else { return }
        cancelTask()
        publish()
        state = .stopped
    }

    private func cancelTask() {
        generation += 1
        task?.cancel()
        task = nil
        flushTask?.cancel()
        flushTask = nil
    }

    /// Принять пачку в буфер; `true` — предел достигнут, дальше не читать.
    private func collect(_ batch: [TextSearchMatch]) -> Bool {
        let room = matchLimit - collected
        if batch.count > room {
            pending += batch.prefix(max(room, 0))
            collected = matchLimit
            isTruncated = true
            return true
        }
        pending += batch
        collected += batch.count
        return false
    }

    private func publishIfDue(_ generation: Int) {
        let now = ContinuousClock.now
        if let lastPublish, now - lastPublish < publishInterval {
            guard flushTask == nil else { return }
            let delay = publishInterval - (now - lastPublish)
            flushTask = Task { [weak self] in
                try? await Task.sleep(for: delay)
                guard let self, !Task.isCancelled, self.generation == generation else { return }
                self.flushTask = nil
                self.publish()
            }
        } else {
            publish()
        }
    }

    /// Перенести накопленное в `files`.
    private func publish() {
        lastPublish = ContinuousClock.now
        guard !pending.isEmpty else { return }
        var files = files
        for match in pending {
            if let index = fileIndex[match.path] {
                files[index].matches.append(match)
            } else {
                fileIndex[match.path] = files.count
                files.append(FileSearchMatches(path: match.path, matches: [match]))
            }
        }
        matchCount += pending.count
        pending = []
        self.files = files
    }

    private func finish(_ generation: Int, _ state: State) {
        guard self.generation == generation else { return }
        flushTask?.cancel()
        flushTask = nil
        publish()
        self.state = state
        task = nil
    }
}
