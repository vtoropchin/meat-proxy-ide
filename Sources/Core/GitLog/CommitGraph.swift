/// Отрезок графа в пределах одной строки таблицы лога.
///
/// Строка делится по высоте пополам: верхняя половина ведёт линии от верхнего края строки
/// к её центру (к узлу коммита или насквозь), нижняя — от центра к нижнему краю. Дорожка —
/// номер колонки графа слева направо. Вместе соседние строки дают непрерывные линии.
public struct GraphEdge: Hashable, Sendable {
    public enum Half: UInt8, Sendable {
        /// От верхнего края (дорожка `from`) к центру (дорожка `to`).
        case upper
        /// От центра (дорожка `from`) к нижнему краю (дорожка `to`).
        case lower
    }

    public var half: Half
    public var from: UInt16
    public var to: UInt16
    /// Номер цвета линии; палитру выбирает UI (по модулю своего числа цветов).
    public var color: UInt16

    public init(_ half: Half, from: Int, to: Int, color: Int) {
        self.half = half
        self.from = UInt16(clamping: from)
        self.to = UInt16(clamping: to)
        self.color = UInt16(clamping: color)
    }
}

/// Строка графа: узел коммита и отрезки линий.
public struct GraphRow: Hashable, Sendable {
    /// Дорожка узла коммита.
    public var lane: UInt16
    /// Цвет узла.
    public var color: UInt16
    public var edges: [GraphEdge]

    /// Число дорожек, занятых в строке (ширина рисования).
    public var width: Int {
        edges.reduce(Int(lane) + 1) { max($0, Int(max($1.from, $1.to)) + 1) }
    }
}

/// Граф истории для таблицы лога: по строке на коммит, в порядке входного списка.
///
/// Вход — коммиты детей раньше родителей (`git log --topo-order`). Родитель, которого нет в
/// списке (обрезан лимитом), — линия уходит вниз за последнюю строку. Дорожки не сдвигаются:
/// линия коммита идёт по одной колонке, освободившиеся колонки занимают новые линии.
public struct CommitGraph: Equatable, Sendable {
    public let rows: [GraphRow]
    /// Наибольшая ширина строки — ширина колонки графа.
    public let maxWidth: Int

    public init(rows: [GraphRow]) {
        self.rows = rows
        self.maxWidth = rows.reduce(0) { max($0, $1.width) }
    }

    public static func layout(_ commits: [Commit]) -> CommitGraph {
        var builder = Builder()
        var rows: [GraphRow] = []
        rows.reserveCapacity(commits.count)
        for commit in commits {
            rows.append(builder.add(commit))
        }
        return CommitGraph(rows: rows)
    }

    /// Состояние раскладки между строками: какой коммит ждёт каждая дорожка.
    private struct Builder {
        var lanes: [ObjectID?] = []
        var colors: [Int] = []
        var nextColor = 0

        mutating func add(_ commit: Commit) -> GraphRow {
            var edges: [GraphEdge] = []
            let converging = lanes.indices.filter { lanes[$0] == commit.id }

            // Верхняя половина: линии, пришедшие сверху.
            let lane = converging.first ?? firstFreeLane()
            // Дорожки, идущие мимо узла: их линия продолжается и в нижней половине.
            var passing: [Int] = []
            for j in lanes.indices {
                guard lanes[j] != nil else { continue }
                if lanes[j] == commit.id {
                    edges.append(GraphEdge(.upper, from: j, to: lane, color: colors[j]))
                } else {
                    edges.append(GraphEdge(.upper, from: j, to: j, color: colors[j]))
                    passing.append(j)
                }
            }
            if converging.isEmpty {
                occupy(lane, with: commit.id)
            }
            let nodeColor = colors[lane]
            // Линии детей сошлись в узле: дорожки, кроме дорожки узла, свободны.
            for j in converging.dropFirst() { lanes[j] = nil }
            lanes[lane] = nil

            // Нижняя половина: из узла к родителям.
            var fromNode: Set<Int> = []
            for (index, parent) in commit.parents.enumerated() {
                let target: Int
                if let existing = lanes.firstIndex(of: parent) {
                    target = existing
                } else if index == 0 {
                    // Первый родитель продолжает линию узла и его цвет.
                    target = lane
                    lanes[lane] = parent
                } else {
                    target = firstFreeLane()
                    occupy(target, with: parent)
                }
                // Линия к первому родителю — цвет узла (ветка коммита), к остальным — цвет
                // дорожки родителя (сливаемая ветка).
                if fromNode.insert(target).inserted {
                    edges.append(GraphEdge(.lower, from: lane, to: target, color: index == 0 ? nodeColor : colors[target]))
                }
            }
            for j in passing {
                edges.append(GraphEdge(.lower, from: j, to: j, color: colors[j]))
            }
            trimTrailingFreeLanes()
            return GraphRow(lane: UInt16(clamping: lane), color: UInt16(clamping: nodeColor), edges: edges)
        }

        private func firstFreeLane() -> Int {
            lanes.firstIndex(where: { $0 == nil }) ?? lanes.count
        }

        /// Занять дорожку новой линией с новым цветом.
        private mutating func occupy(_ lane: Int, with id: ObjectID) {
            if lane == lanes.count {
                lanes.append(id)
                colors.append(nextColor)
            } else {
                lanes[lane] = id
                colors[lane] = nextColor
            }
            nextColor += 1
        }

        private mutating func trimTrailingFreeLanes() {
            while let last = lanes.last, last == nil {
                lanes.removeLast()
                colors.removeLast()
            }
        }
    }
}
