import Core
import Testing

/// Коммит с именем вместо хэша: `c("b", ["a"])` — коммит b с родителем a.
func c(_ id: String, _ parents: [String] = [], subject: String = "", author: String = "Dev") -> Commit {
    let signature = Signature(name: author, email: "\(author.lowercased())@example.com", timestamp: 0)
    return Commit(
        id: ObjectID(id), parents: parents.map(ObjectID.init), author: signature, committer: signature,
        subject: subject.isEmpty ? id : subject)
}

private func upper(_ from: Int, _ to: Int, _ color: Int) -> GraphEdge { GraphEdge(.upper, from: from, to: to, color: color) }
private func lower(_ from: Int, _ to: Int, _ color: Int) -> GraphEdge { GraphEdge(.lower, from: from, to: to, color: color) }

@Suite struct CommitGraphTests {
    @Test func linearHistoryIsOneLane() {
        let graph = CommitGraph.layout([c("c", ["b"]), c("b", ["a"]), c("a")])
        #expect(graph.rows.map(\.lane) == [0, 0, 0])
        #expect(graph.rows[0].edges == [lower(0, 0, 0)])
        #expect(graph.rows[1].edges == [upper(0, 0, 0), lower(0, 0, 0)])
        #expect(graph.rows[2].edges == [upper(0, 0, 0)], "у корня линия вниз не идёт")
        #expect(graph.maxWidth == 1)
    }

    @Test func mergeCommitOpensLaneForSecondParent() {
        // m = merge(b1, f1); b1 и f1 — от a.
        //  m
        //  |\
        //  b1 f1
        //  |/
        //  a
        let graph = CommitGraph.layout([c("m", ["b1", "f1"]), c("b1", ["a"]), c("f1", ["a"]), c("a")])
        #expect(graph.rows.map(\.lane) == [0, 0, 1, 0])
        #expect(graph.rows[0].edges == [lower(0, 0, 0), lower(0, 1, 1)])
        #expect(graph.rows[1].edges == [upper(0, 0, 0), upper(1, 1, 1), lower(0, 0, 0), lower(1, 1, 1)])
        // f1 продолжает дорожку 1, родитель a уже ждёт на дорожке 0 — линия сходится туда.
        #expect(graph.rows[2].edges == [upper(0, 0, 0), upper(1, 1, 1), lower(1, 0, 1), lower(0, 0, 0)])
        #expect(graph.rows[3].edges == [upper(0, 0, 0)])
        #expect(graph.rows[0].color != graph.rows[2].color, "ветка слияния — своим цветом")
        #expect(graph.maxWidth == 2)
    }

    @Test func twoChildrenConvergeIntoParent() {
        // Две ветки (x, y) от общего родителя a, без слияния: обе линии сходятся в a.
        let graph = CommitGraph.layout([c("x", ["a"]), c("y", ["a"]), c("a")])
        #expect(graph.rows.map(\.lane) == [0, 1, 0])
        // y открывает дорожку 1 и сразу сходится к a, который уже ждёт на дорожке 0.
        #expect(graph.rows[1].edges == [upper(0, 0, 0), lower(1, 0, 1), lower(0, 0, 0)])
        #expect(graph.rows[2].edges == [upper(0, 0, 0)])
    }

    @Test func freedLaneIsReusedWithNewColor() {
        // После схождения в a дорожка 1 свободна; следующая независимая линия занимает её.
        let graph = CommitGraph.layout([
            c("x", ["a"]), c("y", ["a"]), c("a", ["r"]), c("z", ["q"]), c("r"), c("q"),
        ])
        #expect(graph.rows[3].lane == 1)
        #expect(graph.rows[3].color == 2)
        #expect(graph.rows[3].edges.contains(upper(0, 0, 0)))
    }

    @Test func octopusMergeOpensLanePerParent() {
        let graph = CommitGraph.layout([c("m", ["a", "b", "d"]), c("a"), c("b"), c("d")])
        #expect(graph.rows[0].edges == [lower(0, 0, 0), lower(0, 1, 1), lower(0, 2, 2)])
        #expect(graph.rows.map(\.lane) == [0, 0, 1, 2])
        #expect(graph.maxWidth == 3)
    }

    @Test func mergeIntoParentAlreadyOnAnotherLane() {
        // m сливает f, чей коммит уже ждёт на дорожке 1 (его ребёнок t выше): линия не дублируется.
        let graph = CommitGraph.layout([c("t", ["f"]), c("m", ["a", "f"]), c("f", ["a"]), c("a")])
        #expect(graph.rows.map(\.lane) == [0, 1, 0, 1])
        #expect(graph.rows[1].edges == [upper(0, 0, 0), lower(1, 1, 1), lower(1, 0, 0), lower(0, 0, 0)])
        // f на дорожке 0, его родитель a уже ждёт на дорожке 1: линия сходится к ней, а сама
        // дорожка 1 идёт насквозь без разрыва.
        #expect(graph.rows[2].edges == [upper(0, 0, 0), upper(1, 1, 1), lower(0, 1, 0), lower(1, 1, 1)])
    }

    @Test func truncatedParentLeavesLineGoingDown() {
        let graph = CommitGraph.layout([c("b", ["a"])])
        #expect(graph.rows[0].edges == [lower(0, 0, 0)])
    }

    @Test func rowsComputedOnDemandMatchSequentialLayout() {
        // Строки вычисляются повтором раскладки от точки сохранения: результат не зависит
        // от интервала точек и от порядка обращения к строкам.
        let commits = SyntheticHistory.make(count: 1500, seed: 23)
        let sequential = CommitGraph.layout(commits, checkpointInterval: 1)
        let stored = CommitGraph(rows: Array(sequential.rows))
        for interval in [7, 64, 5000] {
            let graph = CommitGraph.layout(commits, checkpointInterval: interval)
            #expect(graph == stored, "интервал \(interval)")
            #expect(graph.maxWidth == stored.maxWidth)
            for i in stride(from: commits.count - 1, through: 0, by: -97) {
                #expect(graph.rows[i] == stored.rows[i], "интервал \(interval), строка \(i)")
            }
        }
    }

    @Test func everyLineIsContinuousAcrossRows() {
        // Свойство корректности: что уходит вниз из строки i, приходит сверху в строку i+1,
        // и наоборот — на большой истории со слияниями.
        let commits = SyntheticHistory.make(count: 3000, seed: 7)
        let graph = CommitGraph.layout(commits)
        for i in 0..<(graph.rows.count - 1) {
            let down = Set(graph.rows[i].edges.filter { $0.half == .lower }.map(\.to))
            let up = Set(graph.rows[i + 1].edges.filter { $0.half == .upper }.map(\.from))
            #expect(down == up, "строка \(i)")
            if down != up { break }
        }
        // Узел коммита стоит там, куда приходят линии от его детей.
        for (i, row) in graph.rows.enumerated() {
            for edge in row.edges where edge.half == .upper && edge.from != edge.to {
                #expect(edge.to == row.lane, "строка \(i)")
            }
        }
    }

    @Test func eachParentEdgeReachesItsParentNode() {
        let commits = SyntheticHistory.make(count: 2000, seed: 11)
        let graph = CommitGraph.layout(commits)
        let index = Dictionary(uniqueKeysWithValues: commits.enumerated().map { ($1.id, $0) })
        for (i, commit) in commits.enumerated() {
            for parent in commit.parents {
                guard let target = index[parent] else { continue }
                #expect(Self.follow(graph, fromRow: i, startLane: graph.rows[i].lane, to: target, parentLane: graph.rows[target].lane),
                    "коммит \(i) → родитель \(target)")
            }
        }
    }

    /// Пройти по линиям, выходящим из узла строки `fromRow`, вниз до строки `target`:
    /// одна из них должна войти в узел родителя. Линия, вошедшая в узел промежуточной строки,
    /// принадлежит другому родителю; линия, идущая мимо узла, обязана продолжаться насквозь.
    private static func follow(_ graph: CommitGraph, fromRow: Int, startLane: UInt16, to target: Int, parentLane: UInt16) -> Bool {
        var frontier = Set(graph.rows[fromRow].edges.filter { $0.half == .lower && $0.from == startLane }.map(\.to))
        for r in (fromRow + 1)..<target {
            let row = graph.rows[r]
            var next: Set<UInt16> = []
            for lane in frontier where lane != row.lane {
                guard row.edges.contains(GraphEdge(.upper, from: Int(lane), to: Int(lane), color: 0).ignoringColor(in: row)),
                    row.edges.contains(GraphEdge(.lower, from: Int(lane), to: Int(lane), color: 0).ignoringColor(in: row))
                else { return false }
                next.insert(lane)
            }
            frontier = next
        }
        return graph.rows[target].edges.contains { $0.half == .upper && frontier.contains($0.from) && $0.to == parentLane }
    }
}

extension GraphEdge {
    /// Это же ребро в строке с цветом, взятым из строки (сравнение без учёта цвета).
    func ignoringColor(in row: GraphRow) -> GraphEdge {
        row.edges.first { $0.half == half && $0.from == from && $0.to == to } ?? self
    }
}

/// Синтетическая история с ветками и слияниями в топологическом порядке (дети раньше родителей).
enum SyntheticHistory {
    static func make(count: Int, seed: UInt64) -> [Commit] {
        var random = SplitMix(seed: seed)
        // Строим от корня к вершинам, затем разворачиваем.
        var commits: [Commit] = []
        var heads: [String] = []
        for n in 0..<count {
            let id = String(n)
            var parents: [String] = []
            if !heads.isEmpty {
                let pick = Int(random.next() % UInt64(heads.count))
                parents.append(heads[pick])
                let roll = random.next() % 10
                if roll < 2, heads.count > 1 {
                    // Слияние со второй вершиной.
                    var other = Int(random.next() % UInt64(heads.count))
                    if other == pick { other = (other + 1) % heads.count }
                    parents.append(heads[other])
                    heads.remove(at: max(pick, other))
                    heads.remove(at: min(pick, other))
                } else if roll < 4 {
                    // Новая ветка: вершина остаётся, коммит добавляет ещё одну.
                } else {
                    heads.remove(at: pick)
                }
            }
            heads.append(id)
            if heads.count > 12 { heads.removeFirst() }
            commits.append(c(id, parents))
        }
        return commits.reversed()
    }
}

struct SplitMix {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
