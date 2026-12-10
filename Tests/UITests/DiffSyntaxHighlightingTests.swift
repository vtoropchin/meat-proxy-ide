import AppKit
import Core
import Foundation
import Testing
@testable import UI

private struct OneDiffReader: DiffReading {
    var diff: FileDiff

    func diff(_ target: DiffTarget, paths: [RepoPath], contextLines: Int) async throws -> [FileDiff] { [diff] }

    func content(of path: RepoPath, at version: FileVersion) async throws -> [UInt8] { [] }
}

/// Подсветка: «let» — ключевое слово, цифры — числа.
private struct KeywordHighlighter: SyntaxHighlighting {
    func highlight(_ text: String, path: RepoPath) async -> [SyntaxSpan] {
        let units = Array(text.utf16)
        var spans: [SyntaxSpan] = []
        var index = 0
        while index < units.count {
            if units[index...].starts(with: "let".utf16) {
                spans.append(SyntaxSpan(range: index..<(index + 3), kind: .keyword))
                index += 3
            } else {
                if (0x30...0x39).contains(units[index]) { spans.append(SyntaxSpan(range: index..<(index + 1), kind: .number)) }
                index += 1
            }
        }
        return spans
    }
}

/// Подсветка синтаксиса в diff-вьюере: раскраска приходит после документа и ложится на
/// строки обеих сторон в обоих видах.
@MainActor
@Suite struct DiffSyntaxHighlightingTests {
    private let diff = FileDiff(
        oldPath: "a.swift", newPath: "a.swift", change: .modified, oldMode: "100644", newMode: "100644",
        hunks: [DiffHunk(oldStart: 1, oldCount: 2, newStart: 1, newCount: 2, lines: [
            DiffLine(.context, "let a = 1"), DiffLine(.removed, "x = 2"), DiffLine(.added, "let y = 3"),
        ])])

    private func panes(_ view: DiffViewerView) -> [DiffPaneView] {
        view.subviews.compactMap { ($0 as? NSScrollView)?.documentView as? DiffPaneView }
    }

    @Test func spansReachBothPanesAndUnifiedView() async throws {
        let controller = DiffViewerController(reader: OneDiffReader(diff: diff), highlighter: KeywordHighlighter())
        controller.view.frame = NSRect(x: 0, y: 0, width: 900, height: 400)
        controller.show(.workingTree("a.swift"))
        await controller.waitUntilHighlighted()

        let view = controller.view
        #expect(view.syntax.old[2] == [SyntaxSpan(range: 4..<5, kind: .number)])
        #expect(view.syntax.new[2] == [SyntaxSpan(range: 0..<3, kind: .keyword), SyntaxSpan(range: 8..<9, kind: .number)])
        let sides = panes(view)
        try #require(sides.count == 2)
        #expect(sides[0].lines.map(\.syntax) == [
            [SyntaxSpan(range: 0..<3, kind: .keyword), SyntaxSpan(range: 8..<9, kind: .number)],
            [SyntaxSpan(range: 4..<5, kind: .number)],
        ])
        #expect(sides[1].lines[1].syntax == [SyntaxSpan(range: 0..<3, kind: .keyword), SyntaxSpan(range: 8..<9, kind: .number)])

        // Unified: удалённая строка берёт раскраску старой версии, добавленная — новой.
        view.layoutMode = .unified
        #expect(panes(view)[0].lines.map(\.syntax) == [
            [SyntaxSpan(range: 0..<3, kind: .keyword), SyntaxSpan(range: 8..<9, kind: .number)],
            [SyntaxSpan(range: 4..<5, kind: .number)],
            [SyntaxSpan(range: 0..<3, kind: .keyword), SyntaxSpan(range: 8..<9, kind: .number)],
        ])
    }

    @Test func withoutHighlighterTextStaysPlain() async {
        let controller = DiffViewerController(reader: OneDiffReader(diff: diff), highlighter: nil)
        controller.show(.workingTree("a.swift"))
        await controller.waitUntilHighlighted()
        #expect(controller.view.syntax == .none)
        #expect(panes(controller.view).allSatisfy { $0.lines.allSatisfy(\.syntax.isEmpty) })
    }

    @Test func staleHighlightIsNotAppliedToAnotherDocument() {
        let view = DiffViewerView(frame: NSRect(x: 0, y: 0, width: 600, height: 300))
        let shown = DiffDocument(diff: diff)
        view.show(shown, selectionEnabled: false)
        var other = diff
        other.hunks[0].lines[0] = DiffLine(.context, "let b = 1")
        view.showSyntax(DiffSyntaxHighlights(new: [1: [SyntaxSpan(range: 0..<3, kind: .keyword)]]), for: DiffDocument(diff: other))
        #expect(view.syntax == .none)
    }

    /// Раскраска рисуется цветом токена темы: пиксели ключевого слова — цвета `syntaxKeyword`.
    @Test func keywordIsDrawnInThemeColor() async throws {
        let controller = DiffViewerController(reader: OneDiffReader(diff: diff), highlighter: KeywordHighlighter())
        controller.view.frame = NSRect(x: 0, y: 0, width: 900, height: 400)
        controller.show(.workingTree("a.swift"))
        await controller.waitUntilHighlighted()
        controller.view.layoutSubtreeIfNeeded()
        let pane = try #require(panes(controller.view).first)
        let bounds = NSRect(x: 0, y: 0, width: min(pane.bounds.width, 400), height: pane.metrics.rowHeight)
        let bitmap = try #require(pane.bitmapImageRepForCachingDisplay(in: bounds))
        pane.cacheDisplay(in: bounds, to: bitmap)
        let keyword = try #require(NSColor.theme(.syntaxKeyword).usingColorSpace(.sRGB))
        var found = false
        for x in 0..<bitmap.pixelsWide where !found {
            for y in 0..<bitmap.pixelsHigh {
                guard let pixel = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                if abs(pixel.redComponent - keyword.redComponent) < 0.08,
                    abs(pixel.greenComponent - keyword.greenComponent) < 0.08,
                    abs(pixel.blueComponent - keyword.blueComponent) < 0.08
                {
                    found = true
                    break
                }
            }
        }
        #expect(found)
    }
}
