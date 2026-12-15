/// Ранжирование кандидатов (D3): тот же файл, затем тот же каталог, затем тот же контейнер
/// (namespace/класс), затем остальные; внутри уровня — по пути и строке.
public enum SymbolRanking {
    public static func rank(_ candidates: [SymbolOccurrence], from origin: SymbolOccurrence?, originPath: RepoPath)
        -> [SymbolOccurrence]
    {
        let directory = directory(of: originPath)
        func tier(_ item: SymbolOccurrence) -> Int {
            if item.path == originPath { return 0 }
            if self.directory(of: item.path) == directory { return 1 }
            if let container = origin?.container, item.container == container { return 2 }
            return 3
        }
        return candidates.sorted { lhs, rhs in
            let (l, r) = (tier(lhs), tier(rhs))
            if l != r { return l < r }
            if lhs.path != rhs.path { return lhs.path < rhs.path }
            return lhs.line != rhs.line ? lhs.line < rhs.line : lhs.column < rhs.column
        }
    }

    static func directory(of path: RepoPath) -> String {
        guard let slash = path.rawValue.lastIndex(of: "/") else { return "" }
        return String(path.rawValue[..<slash])
    }
}

/// Совпадение Go to Symbol.
public struct SymbolMatch: Equatable, Sendable {
    public var symbol: SymbolOccurrence
    public var score: Int
    /// Смещения совпавших символов в имени (UTF-16), для подсветки.
    public var matchedOffsets: [Int]

    public init(symbol: SymbolOccurrence, score: Int, matchedOffsets: [Int]) {
        self.symbol = symbol
        self.score = score
        self.matchedOffsets = matchedOffsets
    }
}

public enum SymbolSearchScoring {
    /// Оценка имени по запросу (подпоследовательность без регистра); `nil` — не подходит.
    /// Точное совпадение > префикс > подстрока > подпоследовательность; короче имя — выше.
    public static func match(name: String, query: String) -> (score: Int, offsets: [Int])? {
        let name16 = Array(name.utf16)
        let query16 = Array(query.utf16.filter { $0 != 0x20 })
        guard !query16.isEmpty else { return (0, []) }
        func lower(_ u: UInt16) -> UInt16 { (u >= 0x41 && u <= 0x5A) ? u + 32 : u }
        let n = name16.map(lower), q = query16.map(lower)
        guard n.count >= q.count else { return nil }
        var base = 0
        var offsets: [Int] = []
        if n == q {
            base = 4000
            offsets = Array(0 ..< n.count)
        } else if n.starts(with: q) {
            base = 3000
            offsets = Array(0 ..< q.count)
        } else if let start = indexOf(q, in: n) {
            base = 2000 - min(start, 500)
            offsets = Array(start ..< start + q.count)
        } else {
            var position = 0
            for unit in q {
                guard let found = (position ..< n.count).first(where: { n[$0] == unit }) else { return nil }
                offsets.append(found)
                position = found + 1
            }
            base = 1000
        }
        return (base - min(n.count, 500), offsets)
    }

    private static func indexOf(_ needle: [UInt16], in hay: [UInt16]) -> Int? {
        guard needle.count <= hay.count else { return nil }
        for start in 0 ... (hay.count - needle.count) where hay[start ..< start + needle.count].elementsEqual(needle) {
            return start
        }
        return nil
    }
}

extension Array where Element == SymbolOccurrence {
    /// Группы по файлам в порядке путей, внутри — по строкам (панель «Usages»).
    public func groupedByPath() -> [(path: RepoPath, items: [SymbolOccurrence])] {
        let grouped = Dictionary(grouping: self, by: \.path)
        return grouped.keys.sorted().map { path in
            (path, grouped[path]!.sorted { ($0.line, $0.column) < ($1.line, $1.column) })
        }
    }
}
