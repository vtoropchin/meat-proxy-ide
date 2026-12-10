/// Оценка одного пути по запросу. Сначала запрос ищется в имени файла, затем во всём пути.
///
/// Два прохода по байтам пути, без выделения памяти на каждый путь:
/// 1) с конца — самая поздняя допустимая позиция каждого символа запроса (заодно проверка,
///    что запрос вообще входит подпоследовательностью);
/// 2) с начала — выбор позиций: продолжение подряд идущего совпадения, иначе ближайшая
///    граница слова, иначе первое вхождение, не позже допустимой позиции.
struct FuzzyScorer {
    let query: [UInt8]
    /// Позиции последнего вызова с `keepPositions: true`.
    private(set) var positions: [Int] = []
    private var latest: [Int]

    /// Совпадение в имени файла всегда выше совпадения только по пути.
    static let nameMatchBonus = 1000
    static let charScore = 1
    static let boundaryBonus = 8
    static let consecutiveBonus = 6
    static let nameCharBonus = 2
    static let namePrefixBonus = 12
    static let exactNameBonus = 40
    static let gapPenalty = 2

    init(query: [UInt8]) {
        self.query = query
        latest = Array(repeating: 0, count: query.count)
        positions.reserveCapacity(query.count)
    }

    /// Оценка пути `[start, end)` плоских буферов индекса; `nil` — запрос не входит в путь.
    /// С `keepPositions` позиции совпадений (абсолютные смещения) — в `positions`.
    mutating func score(
        lowered: UnsafeBufferPointer<UInt8>, original: UnsafeBufferPointer<UInt8>,
        start: Int, end: Int, nameStart: Int, keepPositions: Bool
    ) -> Int? {
        if let score = score(
            lowered, original, lower: nameStart, end: end, start: start, nameStart: nameStart,
            keepPositions: keepPositions)
        {
            var total = score + Self.nameMatchBonus
            if query.count == end - nameStart { total += Self.exactNameBonus }
            return total
        }
        return score(
            lowered, original, lower: start, end: end, start: start, nameStart: nameStart,
            keepPositions: keepPositions)
    }

    private mutating func score(
        _ path: UnsafeBufferPointer<UInt8>, _ original: UnsafeBufferPointer<UInt8>,
        lower: Int, end: Int, start: Int, nameStart: Int, keepPositions: Bool
    ) -> Int? {
        let count = query.count
        guard count > 0, end - lower >= count else { return nil }
        if keepPositions { positions.removeAll(keepingCapacity: true) }
        var positions = keepPositions ? self.positions : []
        defer { if keepPositions { self.positions = positions } }
        return query.withUnsafeBufferPointer { query in
            latest.withUnsafeMutableBufferPointer { latest in
                // Проход 1: самые поздние позиции.
                var j = end - 1
                for i in stride(from: count - 1, through: 0, by: -1) {
                    let byte = query[i]
                    while j >= lower && path[j] != byte { j -= 1 }
                    if j < lower { return nil }
                    latest[i] = j
                    j -= 1
                }
                // Проход 2: выбор позиций и оценка.
                var total = 0
                var previous = -2
                var cursor = lower
                for i in 0 ..< count {
                    let byte = query[i]
                    var chosen = -1
                    if i > 0, previous + 1 <= latest[i], path[previous + 1] == byte {
                        chosen = previous + 1
                    } else {
                        var first = -1
                        var k = cursor
                        while k <= latest[i] {
                            if path[k] == byte {
                                if first < 0 { first = k }
                                if Self.isBoundary(k, start: start, original) {
                                    chosen = k
                                    break
                                }
                            }
                            k += 1
                        }
                        if chosen < 0 { chosen = first }
                    }
                    total += Self.charScore
                    if Self.isBoundary(chosen, start: start, original) { total += Self.boundaryBonus }
                    if chosen == previous + 1 {
                        total += Self.consecutiveBonus
                    } else if i > 0 {
                        total -= Self.gapPenalty
                    }
                    if chosen >= nameStart { total += Self.nameCharBonus }
                    if i == 0, chosen == nameStart { total += Self.namePrefixBonus }
                    if keepPositions { positions.append(chosen) }
                    previous = chosen
                    cursor = chosen + 1
                }
                return total
            }
        }
    }

    /// Начало слова: начало пути, после `/ _ - .` или пробела, заглавная после строчной,
    /// цифра после не-цифры.
    @inline(__always)
    static func isBoundary(_ index: Int, start: Int, _ original: UnsafeBufferPointer<UInt8>) -> Bool {
        guard index > start else { return true }
        let previous = original[index - 1]
        switch previous {
        case UInt8(ascii: "/"), UInt8(ascii: "_"), UInt8(ascii: "-"), UInt8(ascii: "."), UInt8(ascii: " "):
            return true
        default:
            break
        }
        let current = original[index]
        if isUpper(current) && isLower(previous) { return true }
        if isDigit(current) && !isDigit(previous) { return true }
        return false
    }

    @inline(__always) private static func isUpper(_ byte: UInt8) -> Bool { byte >= 0x41 && byte <= 0x5A }
    @inline(__always) private static func isLower(_ byte: UInt8) -> Bool { byte >= 0x61 && byte <= 0x7A }
    @inline(__always) private static func isDigit(_ byte: UInt8) -> Bool { byte >= 0x30 && byte <= 0x39 }
}
