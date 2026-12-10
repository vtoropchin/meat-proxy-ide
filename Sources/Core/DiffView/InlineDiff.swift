/// Изменения внутри строки: какие куски старой и новой строки различаются.
///
/// Строки режутся на токены (слово, пробельный промежуток, одиночный знак), токены
/// сравниваются алгоритмом Майерса. Диапазоны — в единицах UTF-16 исходной строки: так их
/// без пересчёта использует отрисовка текста.
public struct InlineChanges: Equatable, Sendable {
    /// Отличающиеся куски старой строки.
    public var old: [Range<Int>]
    /// Отличающиеся куски новой строки.
    public var new: [Range<Int>]

    public init(old: [Range<Int>], new: [Range<Int>]) {
        self.old = old
        self.new = new
    }

    public static let none = InlineChanges(old: [], new: [])
}

public enum InlineDiff {
    /// Строка длиннее этого числа токенов не разбирается: подсветка идёт только фоном строки.
    /// Ограничивает худший случай O(N·D) на минифицированных файлах.
    public static let tokenLimit = 2_000
    /// Больше правок (токенов вставки и удаления) — строки слишком разные, чтобы подсветка
    /// кусков помогала: подсвечивается только фон. Ограничивает время и память O(D²).
    public static let editLimit = 256

    /// Внутристрочные изменения пары строк. Если у строк нет общих непробельных токенов,
    /// подсветка не нужна (строка заменена целиком) — результат `.none`.
    public static func changes(old: String, new: String) -> InlineChanges {
        let oldUnits = Array(old.utf16)
        let newUnits = Array(new.utf16)
        let oldTokens = tokenize(oldUnits)
        let newTokens = tokenize(newUnits)
        guard oldTokens.count <= tokenLimit, newTokens.count <= tokenLimit else { return .none }

        let oldKeys = oldTokens.map { Array(oldUnits[$0]) }
        let newKeys = newTokens.map { Array(newUnits[$0]) }
        guard let common = commonPairs(oldKeys, newKeys, maxEdits: editLimit) else { return .none }
        let meaningful = common.contains { pair in
            !oldKeys[pair.old].allSatisfy(isWhitespace)
        }
        guard meaningful else { return .none }

        var oldKept = [Bool](repeating: false, count: oldTokens.count)
        var newKept = [Bool](repeating: false, count: newTokens.count)
        for pair in common {
            oldKept[pair.old] = true
            newKept[pair.new] = true
        }
        return InlineChanges(
            old: merged(oldTokens, kept: oldKept), new: merged(newTokens, kept: newKept))
    }

    // MARK: Токены

    /// Слово — буквы, цифры, `_` и любые не-ASCII единицы; пробельный промежуток; иначе один знак.
    static func tokenize(_ units: [UInt16]) -> [Range<Int>] {
        var tokens: [Range<Int>] = []
        var index = 0
        while index < units.count {
            let start = index
            let unit = units[index]
            if isWord(unit) {
                while index < units.count, isWord(units[index]) { index += 1 }
            } else if isWhitespace(unit) {
                while index < units.count, isWhitespace(units[index]) { index += 1 }
            } else {
                index += 1
            }
            tokens.append(start..<index)
        }
        return tokens
    }

    private static func isWord(_ unit: UInt16) -> Bool {
        switch unit {
        case 0x30...0x39, 0x41...0x5A, 0x61...0x7A, 0x5F: true
        case 0x80...: true
        default: false
        }
    }

    private static func isWhitespace(_ unit: UInt16) -> Bool {
        unit == 0x20 || unit == 0x09 || unit == 0x0D
    }

    /// Изменённые токены, склеенные в непрерывные диапазоны.
    private static func merged(_ tokens: [Range<Int>], kept: [Bool]) -> [Range<Int>] {
        var ranges: [Range<Int>] = []
        for (index, token) in tokens.enumerated() where !kept[index] {
            if let last = ranges.last, last.upperBound == token.lowerBound {
                ranges[ranges.count - 1] = last.lowerBound..<token.upperBound
            } else {
                ranges.append(token)
            }
        }
        return ranges
    }

    // MARK: Майерс

    struct Pair: Equatable {
        var old: Int
        var new: Int
    }

    /// Общие элементы двух последовательностей (наибольшая общая подпоследовательность
    /// по алгоритму Майерса O((N+M)·D)), по возрастанию индексов. Больше `maxEdits` правок — `nil`.
    ///
    /// Для обратного прохода на каждом шаге d хранится только живой срез фронта
    /// (диагонали -d...d), поэтому память — O(D²), а не O(D·(N+M)).
    static func commonPairs<T: Equatable>(_ a: [T], _ b: [T], maxEdits: Int = .max) -> [Pair]? {
        let n = a.count
        let m = b.count
        let max = n + m
        guard max > 0 else { return [] }
        let limit = Swift.min(max, maxEdits)
        let offset = max
        var v = [Int](repeating: 0, count: 2 * max + 2)
        // trace[d][k + d] — фронт перед шагом d на диагонали k.
        var trace: [[Int]] = []
        var found = false
        outer: for d in 0...limit {
            trace.append(Array(v[(offset - d)...(offset + d)]))
            for k in stride(from: -d, through: d, by: 2) {
                var x: Int
                if k == -d || (k != d && v[offset + k - 1] < v[offset + k + 1]) {
                    x = v[offset + k + 1]
                } else {
                    x = v[offset + k - 1] + 1
                }
                var y = x - k
                while x < n, y < m, a[x] == b[y] {
                    x += 1
                    y += 1
                }
                v[offset + k] = x
                if x >= n, y >= m {
                    found = true
                    break outer
                }
            }
        }
        guard found else { return nil }

        // Обратный проход по сохранённым фронтам: диагонали — общие элементы.
        var pairs: [Pair] = []
        var x = n
        var y = m
        for d in stride(from: trace.count - 1, through: 0, by: -1) {
            let front = trace[d]
            let k = x - y
            let previousK: Int
            if k == -d || (k != d && front[k - 1 + d] < front[k + 1 + d]) {
                previousK = k + 1
            } else {
                previousK = k - 1
            }
            let previousX = d == 0 ? 0 : front[previousK + d]
            let previousY = previousX - previousK
            while x > previousX, y > previousY {
                x -= 1
                y -= 1
                pairs.append(Pair(old: x, new: y))
            }
            if d == 0 { break }
            x = previousX
            y = previousY
        }
        return pairs.reversed()
    }
}
