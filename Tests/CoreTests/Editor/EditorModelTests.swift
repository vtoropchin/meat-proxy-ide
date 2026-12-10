@testable import Core
import Testing

// MARK: - Декодирование файла

@Suite struct TextDecodingTests {
    let policy = TextDecodingPolicy(readOnlyThreshold: 100, maxBytes: 1000)

    @Test func utf8TextIsEditable() {
        let content = policy.decode(Array("let x = 1\n".utf8))
        #expect(content == .text("let x = 1\n", encoding: TextEncoding(), readOnly: false))
    }

    @Test func largeTextIsReadOnly() {
        let bytes = Array(String(repeating: "a", count: 101).utf8)
        guard case .text(_, _, let readOnly) = policy.decode(bytes) else {
            Issue.record("expected text")
            return
        }
        #expect(readOnly)
    }

    @Test func tooLargeIsUnsupported() {
        #expect(policy.decode(.tooLarge(size: 5000)) == .unsupported(.tooLarge(size: 5000)))
        #expect(policy.decode([UInt8](repeating: 65, count: 1001)) == .unsupported(.tooLarge(size: 1001)))
    }

    @Test func nulByteMeansBinary() {
        #expect(policy.decode([0x50, 0x4B, 0x00, 0x03]) == .unsupported(.binary))
    }

    @Test func invalidUTF8IsUnsupported() {
        #expect(policy.decode([0x66, 0xFF, 0xFE, 0x67]) == .unsupported(.notUTF8))
    }

    @Test func byteOrderMarkIsStrippedAndRestored() {
        let bytes: [UInt8] = [0xEF, 0xBB, 0xBF] + Array("x\r\ny".utf8)
        guard case .text(let text, let encoding, _) = policy.decode(bytes) else {
            Issue.record("expected text")
            return
        }
        #expect(text == "x\r\ny")
        #expect(encoding.byteOrderMark)
        #expect(encoding.encode(text) == bytes)
    }
}

// MARK: - Переход к строке

@Suite struct TextPositionTests {
    @Test func parsesLineAndColumn() {
        #expect(TextPosition.parse("42") == TextPosition(line: 42))
        #expect(TextPosition.parse(" 7:3 ") == TextPosition(line: 7, column: 3))
    }

    @Test func rejectsGarbage() {
        for input in ["", "abc", "0", "-1", "3:", "3:0", "1:2:3"] {
            #expect(TextPosition.parse(input) == nil, "\(input)")
        }
    }
}

// MARK: - Отметки на полях

@Suite struct LineChangeMarkersTests {
    @Test func identicalTextHasNoMarkers() {
        #expect(LineChangeMarkers.compute(base: "a\nb\n", current: "a\nb\n").isEmpty)
    }

    @Test func addedLines() {
        let markers = LineChangeMarkers.compute(base: "a\nb\n", current: "a\nx\ny\nb\n")
        #expect(markers == [LineChangeMarker(kind: .added, lines: 1..<3)])
    }

    @Test func modifiedLine() {
        let markers = LineChangeMarkers.compute(base: "a\nb\nc\n", current: "a\nB\nc\n")
        #expect(markers == [LineChangeMarker(kind: .modified, lines: 1..<2)])
    }

    @Test func deletedLines() {
        let markers = LineChangeMarkers.compute(base: "a\nb\nc\nd\n", current: "a\nd\n")
        #expect(markers == [LineChangeMarker(kind: .deleted, lines: 1..<1)])
    }

    @Test func severalHunks() {
        let base = "1\n2\n3\n4\n5\n6\n7\n"
        let current = "0\n1\n2\nX\n4\n5\n7\n"
        let markers = LineChangeMarkers.compute(base: base, current: current)
        #expect(markers == [
            LineChangeMarker(kind: .added, lines: 0..<1),
            LineChangeMarker(kind: .modified, lines: 3..<4),
            LineChangeMarker(kind: .deleted, lines: 6..<6),
        ])
    }

    @Test func emptyBaseMarksEverythingAdded() {
        let markers = LineChangeMarkers.compute(base: "", current: "a\nb")
        #expect(markers == [LineChangeMarker(kind: .modified, lines: 0..<2)])
    }

    @Test func tooManyEditsCollapseIntoOneBlock() {
        let base = (0..<50).map { "old\($0)" }.joined(separator: "\n")
        let current = (0..<50).map { "new\($0)" }.joined(separator: "\n")
        let markers = LineChangeMarkers.compute(base: base, current: current, maxEdits: 10)
        #expect(markers == [LineChangeMarker(kind: .modified, lines: 0..<50)])
    }

    @Test func hunksReconstructCurrentOnRandomInputs() throws {
        // Свойство: вне блоков строки базы и буфера совпадают по порядку, блоки упорядочены.
        var generator = SplitMix(seed: 42)
        for _ in 0..<300 {
            let base = (0..<Int(generator.next() % 30)).map { _ in Int(generator.next() % 5) }
            let current = (0..<Int(generator.next() % 30)).map { _ in Int(generator.next() % 5) }
            let hunks = try #require(LineChangeMarkers.myersHunks(base, current, maxEdits: 1_000))
            var oldIndex = 0
            var newIndex = 0
            for hunk in hunks {
                #expect(hunk.old.lowerBound - oldIndex == hunk.new.lowerBound - newIndex)
                #expect(Array(base[oldIndex..<hunk.old.lowerBound]) == Array(current[newIndex..<hunk.new.lowerBound]))
                #expect(!(hunk.old.isEmpty && hunk.new.isEmpty))
                oldIndex = hunk.old.upperBound
                newIndex = hunk.new.upperBound
            }
            #expect(Array(base[oldIndex...]) == Array(current[newIndex...]))
            // Минимальность: число правок не больше, чем у LCS динамическим программированием.
            let edits = hunks.reduce(0) { $0 + $1.old.count + $1.new.count }
            #expect(edits == base.count + current.count - 2 * lcs(base, current))
        }
    }

    private func lcs(_ a: [Int], _ b: [Int]) -> Int {
        var table = [[Int]](repeating: [Int](repeating: 0, count: b.count + 1), count: a.count + 1)
        for i in stride(from: a.count - 1, through: 0, by: -1) {
            for j in stride(from: b.count - 1, through: 0, by: -1) {
                table[i][j] = a[i] == b[j] ? table[i + 1][j + 1] + 1 : max(table[i + 1][j], table[i][j + 1])
            }
        }
        return table[0][0]
    }

    @Test func tenThousandLinesWithOneEditIsFast() {
        let base = (0..<10_000).map { "line \($0) of a reasonably long source file" }
        var current = base
        current[5_000] = "changed"
        let clock = ContinuousClock()
        var markers: [LineChangeMarker] = []
        let elapsed = clock.measure {
            markers = LineChangeMarkers.compute(base: base.joined(separator: "\n"), current: current.joined(separator: "\n"))
        }
        #expect(markers == [LineChangeMarker(kind: .modified, lines: 5_000..<5_001)])
        #expect(elapsed < .seconds(1))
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

@Suite struct RelativePathTests {
    let root = RepositoryRoot(path: "/Users/me/repo")

    @Test func fileInsideRoot() {
        #expect(root.relativePath(ofFile: "/Users/me/repo/Sources/a.swift") == "Sources/a.swift")
        #expect(RepositoryRoot(path: "/Users/me/repo/").relativePath(ofFile: "/Users/me/repo/a") == "a")
    }

    @Test func outsideOrRootItself() {
        #expect(root.relativePath(ofFile: "/Users/me/repo") == nil)
        #expect(root.relativePath(ofFile: "/Users/me/repo2/a") == nil)
        #expect(root.relativePath(ofFile: "/Users/me/repo/../x") == nil)
    }
}

@Suite struct LineChangeMarkersLineEndingTests {
    @Test func crlfLinesAreSeparateLines() {
        let base = (1...100).map { "line \($0)" }.joined(separator: "\r\n")
        var lines = (1...100).map { "line \($0)" }
        lines[49] = "changed"
        let markers = LineChangeMarkers.compute(base: base, current: lines.joined(separator: "\r\n"))
        #expect(markers == [LineChangeMarker(kind: .modified, lines: 49..<50)])
    }

    @Test func lfBaseAgainstCrlfBufferMarksEveryLine() {
        // autocrlf: HEAD с LF, буфер с CRLF — строки различаются (\r входит в строку), но их число совпадает.
        let markers = LineChangeMarkers.compute(base: "a\nb\nc", current: "a\r\nb\r\nc")
        #expect(markers == [LineChangeMarker(kind: .modified, lines: 0..<2)])
    }
}
