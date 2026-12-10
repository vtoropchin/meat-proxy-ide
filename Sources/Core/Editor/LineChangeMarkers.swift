/// Отметка на полях редактора: изменение строк буфера относительно базовой версии (HEAD).
public struct LineChangeMarker: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case added
        case modified
        /// Строки базы удалены; `lines` пуст и указывает, перед какой строкой буфера.
        case deleted
    }

    public var kind: Kind
    /// Строки буфера (с нуля). Для `deleted` — пустой диапазон в точке удаления.
    public var lines: Range<Int>

    public init(kind: Kind, lines: Range<Int>) {
        self.kind = kind
        self.lines = lines
    }
}

/// Сравнение текста буфера с базой по строкам (Myers) и перевод разницы в отметки на полях.
public enum LineChangeMarkers {
    /// Потолок числа правок для точного сравнения. Дальше разница помечается одним блоком:
    /// время и память остаются ограниченными на любых файлах.
    public static let defaultMaxEdits = 1_000

    public static func compute(base: String, current: String, maxEdits: Int = defaultMaxEdits) -> [LineChangeMarker] {
        var interner: [Substring: Int] = [:]
        // Деление по байту \n, а не по Character: для Swift "\r\n" — одна графема, и файл с CRLF
        // при split(separator: "\n") оказался бы одной строкой. \r остаётся в конце строки.
        func ids(_ text: String) -> [Int] {
            text.utf8.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: false).map { bytes in
                let line = Substring(bytes)
                if let id = interner[line] { return id }
                let id = interner.count
                interner[line] = id
                return id
            }
        }
        return compute(base: ids(base), current: ids(current), maxEdits: maxEdits)
    }

    /// Сравнение последовательностей идентификаторов строк.
    static func compute(base: [Int], current: [Int], maxEdits: Int) -> [LineChangeMarker] {
        // Общие начало и конец не участвуют в поиске: обычно правка локальна.
        var prefix = 0
        while prefix < base.count, prefix < current.count, base[prefix] == current[prefix] { prefix += 1 }
        var suffix = 0
        while suffix < base.count - prefix, suffix < current.count - prefix,
            base[base.count - 1 - suffix] == current[current.count - 1 - suffix]
        {
            suffix += 1
        }
        let old = Array(base[prefix..<(base.count - suffix)])
        let new = Array(current[prefix..<(current.count - suffix)])
        if old.isEmpty && new.isEmpty { return [] }

        let hunks = myersHunks(old, new, maxEdits: maxEdits)
            ?? [Hunk(old: 0..<old.count, new: 0..<new.count)]
        return hunks.map { hunk in
            let lines = (hunk.new.lowerBound + prefix)..<(hunk.new.upperBound + prefix)
            if hunk.new.isEmpty { return LineChangeMarker(kind: .deleted, lines: lines) }
            if hunk.old.isEmpty { return LineChangeMarker(kind: .added, lines: lines) }
            return LineChangeMarker(kind: .modified, lines: lines)
        }
    }

    struct Hunk: Equatable {
        var old: Range<Int>
        var new: Range<Int>
    }

    /// Блоки различий по кратчайшему сценарию правок (Myers, O((N+M)·D)).
    /// `nil` — правок больше `maxEdits`.
    static func myersHunks(_ a: [Int], _ b: [Int], maxEdits: Int) -> [Hunk]? {
        let n = a.count
        let m = b.count
        let limit = min(n + m, maxEdits)
        // v[k] — дальний x на диагонали k; индекс k + offset.
        let offset = limit + 1
        var v = [Int](repeating: 0, count: 2 * limit + 3)
        // trace[d] — состояние v после шага d - 1, только диагонали -(d-1)...(d-1).
        var trace: [[Int]] = []
        var found: Int?
        search: for d in 0...limit {
            trace.append(d == 0 ? [] : Array(v[(offset - d + 1)...(offset + d - 1)]))
            for k in stride(from: -d, through: d, by: 2) {
                var x: Int
                if d == 0 {
                    x = 0
                } else if k == -d || (k != d && v[offset + k - 1] < v[offset + k + 1]) {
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
                if x >= n && y >= m {
                    found = d
                    break search
                }
            }
        }
        guard let edits = found else { return nil }

        // Обратный проход: совпавшие пары строк от конца к началу.
        var matches: [(Int, Int)] = []
        var x = n
        var y = m
        for d in stride(from: edits, through: 0, by: -1) {
            let k = x - y
            var prevX = 0
            var prevY = 0
            if d > 0 {
                let row = trace[d]
                func at(_ diagonal: Int) -> Int { row[diagonal + d - 1] }
                let prevK = (k == -d || (k != d && at(k - 1) < at(k + 1))) ? k + 1 : k - 1
                prevX = at(prevK)
                prevY = prevX - prevK
            }
            while x > prevX, y > prevY {
                x -= 1
                y -= 1
                matches.append((x, y))
            }
            if d > 0 {
                x = prevX
                y = prevY
            }
        }

        // Промежутки между совпадениями — блоки правок.
        var hunks: [Hunk] = []
        var oldStart = 0
        var newStart = 0
        for (mx, my) in matches.reversed() {
            if mx > oldStart || my > newStart {
                hunks.append(Hunk(old: oldStart..<mx, new: newStart..<my))
            }
            oldStart = mx + 1
            newStart = my + 1
        }
        if oldStart < n || newStart < m {
            hunks.append(Hunk(old: oldStart..<n, new: newStart..<m))
        }
        return hunks
    }
}
