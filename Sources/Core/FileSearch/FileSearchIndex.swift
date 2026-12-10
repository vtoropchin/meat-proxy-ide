/// Найденный файл: путь, оценка и совпавшие позиции для подсветки.
public struct FileMatch: Hashable, Sendable {
    public let path: RepoPath
    /// Больше — выше в списке.
    public let score: Int
    /// Смещения совпавших байт в `path.rawValue.utf8`, по возрастанию.
    public let matchedOffsets: [Int]
    /// Смещение имени файла (после последнего `/`) в `path.rawValue.utf8`.
    public let fileNameOffset: Int

    public init(path: RepoPath, score: Int, matchedOffsets: [Int], fileNameOffset: Int) {
        self.path = path
        self.score = score
        self.matchedOffsets = matchedOffsets
        self.fileNameOffset = fileNameOffset
    }

    /// Совпавшие участки пути — диапазоны подряд идущих совпадений, для подсветки.
    /// Смещение внутри многобайтного символа пропускается.
    public var highlightRanges: [Range<String.Index>] {
        let text = path.rawValue
        let utf8 = text.utf8
        var ranges: [Range<String.Index>] = []
        var runStart: Int?
        var previous = -2
        func close(_ end: Int) {
            guard let start = runStart,
                let lower = String.Index(utf8.index(utf8.startIndex, offsetBy: start), within: text),
                let upper = String.Index(utf8.index(utf8.startIndex, offsetBy: end), within: text),
                lower < upper
            else { return }
            ranges.append(lower ..< upper)
        }
        for offset in matchedOffsets where offset < utf8.count {
            if offset != previous + 1 {
                close(previous + 1)
                runStart = offset
            }
            previous = offset
        }
        close(previous + 1)
        return ranges
    }
}

/// Результат поиска. Хранит кандидатов, чтобы следующий символ запроса уточнял поиск,
/// а не перебирал весь проект заново.
public struct FileSearchResult: Sendable {
    /// Нормализованный запрос (нижний регистр ASCII, без пробелов).
    public let query: [UInt8]
    /// Лучшие совпадения по убыванию оценки, не больше лимита.
    public let matches: [FileMatch]
    /// Сколько файлов подходит всего.
    public let totalCount: Int
    let candidates: [Int32]
    let token: IndexToken
}

/// Неизменяемый индекс путей проекта для нечёткого поиска (fuzzy, как Go to File в JetBrains).
///
/// Совпадение — символы запроса по порядку (подпоследовательность), без учёта регистра ASCII.
/// Выше стоят совпадения в имени файла, на границах слов (`/`, `_`, `-`, `.`, camelCase),
/// подряд идущие и с начала имени; при равенстве — более короткий путь, затем порядок индекса
/// (у списка файлов проекта — алфавитный). Пробелы в запросе не значимы.
///
/// Байты всех путей лежат в двух плоских буферах (как есть и в нижнем регистре ASCII):
/// перебор 50 000 путей не трогает счётчики ссылок и не выделяет память на путь.
public struct FileSearchIndex: Sendable {
    /// Пути в порядке индекса.
    public let paths: [RepoPath]
    /// Байты путей подряд, в нижнем регистре ASCII.
    let lowered: [UInt8]
    /// Байты путей подряд, как есть (для границ camelCase).
    let original: [UInt8]
    /// Начало пути `i` в буферах — `starts[i]`, конец — `starts[i + 1]`.
    let starts: [Int32]
    /// Начало имени файла пути `i` в буферах (абсолютное смещение).
    let nameStarts: [Int32]
    let token = IndexToken()

    public init(paths: [RepoPath]) {
        self.paths = paths
        var original: [UInt8] = []
        var starts: [Int32] = [0]
        var nameStarts: [Int32] = []
        starts.reserveCapacity(paths.count + 1)
        nameStarts.reserveCapacity(paths.count)
        for path in paths {
            let start = original.count
            original.append(contentsOf: path.rawValue.utf8)
            let slash = original[start...].lastIndex(of: UInt8(ascii: "/"))
            nameStarts.append(Int32(slash.map { $0 + 1 } ?? start))
            starts.append(Int32(original.count))
        }
        self.original = original
        self.lowered = original.map(asciiLowered)
        self.starts = starts
        self.nameStarts = nameStarts
    }

    public var count: Int { paths.count }

    /// Нормализация запроса: нижний регистр ASCII, без пробельных символов.
    public static func normalize(_ query: String) -> [UInt8] {
        query.utf8.filter { $0 != 0x20 && $0 != 0x09 && $0 != 0x0A && $0 != 0x0D }.map(asciiLowered)
    }

    /// Поиск по запросу. `refining` — прошлый результат этого индекса: если новый запрос его
    /// продолжает, перебираются только прежние кандидаты. Пустой запрос — все файлы в порядке
    /// индекса (первые `limit`): так список недавних файлов сохраняет свой порядок.
    public func search(_ query: String, limit: Int = 200, refining previous: FileSearchResult? = nil)
        -> FileSearchResult
    {
        let normalized = Self.normalize(query)
        let limit = max(limit, 0)
        let candidates: [Int32]
        if let previous, previous.token === token, normalized.starts(with: previous.query) {
            candidates = previous.candidates
        } else {
            candidates = Array(0 ..< Int32(paths.count))
        }
        guard !normalized.isEmpty else {
            let matches = candidates.prefix(limit).map { index in
                FileMatch(path: paths[Int(index)], score: 0, matchedOffsets: [],
                    fileNameOffset: Int(nameStarts[Int(index)] - starts[Int(index)]))
            }
            return FileSearchResult(
                query: normalized, matches: matches, totalCount: candidates.count, candidates: candidates, token: token)
        }

        var scorer = FuzzyScorer(query: normalized)
        var matched: [Int32] = []
        matched.reserveCapacity(candidates.count)
        var best = TopRanked(capacity: limit)
        lowered.withUnsafeBufferPointer { lowered in
            original.withUnsafeBufferPointer { original in
                starts.withUnsafeBufferPointer { starts in
                    nameStarts.withUnsafeBufferPointer { nameStarts in
                        for index in candidates {
                            let i = Int(index)
                            let start = Int(starts[i]), end = Int(starts[i + 1])
                            guard let score = scorer.score(
                                lowered: lowered, original: original, start: start, end: end,
                                nameStart: Int(nameStarts[i]), keepPositions: false)
                            else { continue }
                            matched.append(index)
                            best.insert(Ranked(score: score, length: end - start, index: index))
                        }
                    }
                }
            }
        }
        let matches = best.sorted().map { item -> FileMatch in
            let i = Int(item.index)
            let start = Int(starts[i])
            let score = lowered.withUnsafeBufferPointer { lowered in
                original.withUnsafeBufferPointer { original in
                    scorer.score(
                        lowered: lowered, original: original, start: start, end: Int(starts[i + 1]),
                        nameStart: Int(nameStarts[i]), keepPositions: true)
                }
            }
            return FileMatch(
                path: paths[i], score: score ?? item.score, matchedOffsets: scorer.positions.map { $0 - start },
                fileNameOffset: Int(nameStarts[i]) - start)
        }
        return FileSearchResult(
            query: normalized, matches: matches, totalCount: matched.count, candidates: matched, token: token)
    }
}

/// Кандидат в выдачу: выше оценка, затем короче путь, затем меньше индекс.
struct Ranked {
    let score: Int
    let length: Int
    let index: Int32

    /// `self` стоит в выдаче выше `other`.
    @inline(__always)
    func ranks(above other: Ranked) -> Bool {
        if score != other.score { return score > other.score }
        if length != other.length { return length < other.length }
        return index < other.index
    }
}

/// Лучшие `capacity` кандидатов: куча с худшим в корне, вставка — O(log capacity).
/// Полная сортировка всех совпадений (до 50 000 на первый символ) не нужна.
struct TopRanked {
    let capacity: Int
    private var heap: [Ranked] = []

    init(capacity: Int) {
        self.capacity = capacity
        heap.reserveCapacity(capacity)
    }

    mutating func insert(_ item: Ranked) {
        guard capacity > 0 else { return }
        if heap.count < capacity {
            heap.append(item)
            siftUp(heap.count - 1)
        } else if item.ranks(above: heap[0]) {
            heap[0] = item
            siftDown(0)
        }
    }

    /// Кандидаты от лучшего к худшему.
    func sorted() -> [Ranked] {
        heap.sorted { $0.ranks(above: $1) }
    }

    // Корень — худший: родитель «ниже» детей.
    private mutating func siftUp(_ index: Int) {
        var child = index
        while child > 0 {
            let parent = (child - 1) / 2
            guard heap[parent].ranks(above: heap[child]) else { return }
            heap.swapAt(parent, child)
            child = parent
        }
    }

    private mutating func siftDown(_ index: Int) {
        var parent = index
        while true {
            let left = 2 * parent + 1, right = left + 1
            var worst = parent
            if left < heap.count, heap[worst].ranks(above: heap[left]) { worst = left }
            if right < heap.count, heap[worst].ranks(above: heap[right]) { worst = right }
            guard worst != parent else { return }
            heap.swapAt(parent, worst)
            parent = worst
        }
    }
}

/// Идентичность индекса: результат одного индекса не уточняет поиск в другом.
final class IndexToken: Sendable {}

@inline(__always)
private func asciiLowered(_ byte: UInt8) -> UInt8 {
    byte >= 0x41 && byte <= 0x5A ? byte + 0x20 : byte
}
