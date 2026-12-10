import Testing
@testable import Core

/// Фейковая подсветка: каждое «let» — ключевое слово, «/*…*/» — комментарий; запоминает вызовы.
private actor FakeHighlighter: SyntaxHighlighting {
    private(set) var calls: [(text: String, path: RepoPath)] = []

    func highlight(_ text: String, path: RepoPath) async -> [SyntaxSpan] {
        calls.append((text, path))
        let units = Array(text.utf16)
        var spans: [SyntaxSpan] = []
        var index = 0
        while index < units.count {
            if units[index...].starts(with: "/*".utf16), let end = Self.find("*/", in: units, from: index + 2) {
                spans.append(SyntaxSpan(range: index..<(end + 2), kind: .comment))
                index = end + 2
            } else if units[index...].starts(with: "let".utf16) {
                spans.append(SyntaxSpan(range: index..<(index + 3), kind: .keyword))
                index += 3
            } else {
                index += 1
            }
        }
        return spans
    }

    private static func find(_ token: String, in units: [UInt16], from start: Int) -> Int? {
        let needle = Array(token.utf16)
        var index = start
        while index + needle.count <= units.count {
            if Array(units[index..<(index + needle.count)]) == needle { return index }
            index += 1
        }
        return nil
    }
}

@Suite struct DiffSyntaxTests {
    /// Старый: «let a», «/* x», «y */», «let b». Новый: «let a», «let c», «/* x», «y */».
    private let diff = FileDiff(
        oldPath: "old.swift", newPath: "new.swift", change: .renamed, oldMode: "100644", newMode: "100644",
        hunks: [
            DiffHunk(oldStart: 1, oldCount: 4, newStart: 1, newCount: 4, lines: [
                DiffLine(.context, "let a"), DiffLine(.added, "let c"), DiffLine(.context, "/* x"),
                DiffLine(.context, "y */"), DiffLine(.removed, "let b"),
            ]),
        ])

    @Test func eachSideIsHighlightedAsAWholeFileAndSplitByLine() async {
        let highlighter = FakeHighlighter()
        let result = await DiffSyntax.highlight(DiffDocument(diff: diff), using: highlighter)
        let calls = await highlighter.calls
        #expect(calls.map(\.path) == ["old.swift", "new.swift"])
        #expect(calls.map(\.text) == ["let a\n/* x\ny */\nlet b", "let a\nlet c\n/* x\ny */"])

        #expect(result.old[1] == [SyntaxSpan(range: 0..<3, kind: .keyword)])
        // Многострочный комментарий делится по строкам: перевод строки не входит.
        #expect(result.old[2] == [SyntaxSpan(range: 0..<4, kind: .comment)])
        #expect(result.old[3] == [SyntaxSpan(range: 0..<4, kind: .comment)])
        #expect(result.old[4] == [SyntaxSpan(range: 0..<3, kind: .keyword)])
        #expect(result.new[2] == [SyntaxSpan(range: 0..<3, kind: .keyword)])
        #expect(result.new[3] == [SyntaxSpan(range: 0..<4, kind: .comment)])
        #expect(result.spans(line: 4, old: false) == [SyntaxSpan(range: 0..<4, kind: .comment)])
        #expect(result.spans(line: nil, old: true).isEmpty)
    }

    @Test func addedFileHasOnlyTheNewSide() async {
        let added = FileDiff(
            oldPath: nil, newPath: "a.swift", change: .added, oldMode: nil, newMode: "100644",
            hunks: [DiffHunk(oldStart: 0, oldCount: 0, newStart: 1, newCount: 1, lines: [DiffLine(.added, "let x")])])
        let highlighter = FakeHighlighter()
        let result = await DiffSyntax.highlight(DiffDocument(diff: added), using: highlighter)
        #expect(await highlighter.calls.map(\.path) == ["a.swift"])
        #expect(result.old.isEmpty)
        #expect(result.new[1] == [SyntaxSpan(range: 0..<3, kind: .keyword)])
    }

    @Test func binaryDiffIsNotHighlighted() async {
        let binary = FileDiff(
            oldPath: "i.png", newPath: "i.png", change: .modified, oldMode: "100644", newMode: "100644",
            isBinary: true, hunks: [])
        let highlighter = FakeHighlighter()
        #expect(await DiffSyntax.highlight(DiffDocument(diff: binary), using: highlighter) == .none)
        #expect(await highlighter.calls.isEmpty)
    }

    @Test func spansAcrossEmptyLinesAndUnicodeStayInLineCoordinates() {
        let side = DiffSyntax.SideText([
            DiffCell(number: 10, text: "é😀", line: DiffLineID(hunk: 0, line: 0)),
            DiffCell(number: 11, text: "", line: DiffLineID(hunk: 0, line: 1)),
            DiffCell(number: 12, text: "ab", line: DiffLineID(hunk: 0, line: 2)),
        ])
        #expect(side.text == "é😀\n\nab")
        // «😀» — 2 единицы UTF-16 со смещения 1; участок 1..<6 тянется до «a» третьей строки.
        let split = side.split([SyntaxSpan(range: 1..<6, kind: .string)])
        #expect(split[10] == [SyntaxSpan(range: 1..<3, kind: .string)])
        #expect(split[11] == nil)
        #expect(split[12] == [SyntaxSpan(range: 0..<1, kind: .string)])
    }
}
