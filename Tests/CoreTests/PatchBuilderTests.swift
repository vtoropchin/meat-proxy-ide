import Core
import Testing

@Suite struct PatchBuilderTests {
    /// `a b c d` → `a B c D e`: чанк 0 — замена b, чанк 1 — замена d и добавление e.
    private let diff = FileDiff(
        oldPath: "dir/f.txt", newPath: "dir/f.txt", change: .modified, oldMode: "100644", newMode: "100644",
        hunks: [
            DiffHunk(oldStart: 1, oldCount: 3, newStart: 1, newCount: 3, section: "top", lines: [
                DiffLine(.context, "a"), DiffLine(.removed, "b"), DiffLine(.added, "B"), DiffLine(.context, "c"),
            ]),
            DiffHunk(oldStart: 4, oldCount: 1, newStart: 4, newCount: 2, lines: [
                DiffLine(.removed, "d"), DiffLine(.added, "D"), DiffLine(.added, "e", missingNewline: true),
            ]),
        ])

    @Test func stagingWholeHunkKeepsItAsIs() throws {
        let patch = try #require(
            try PatchBuilder.patch(for: diff, selecting: PatchBuilder.changeLines(ofHunk: 0, in: diff), direction: .stage))
        #expect(!patch.reverse)
        #expect(patch.text == """
            diff --git "a/dir/f.txt" "b/dir/f.txt"
            --- "a/dir/f.txt"
            +++ "b/dir/f.txt"
            @@ -1,3 +1,3 @@ top
             a
            -b
            +B
             c

            """)
    }

    @Test func stagingDropsUnselectedAdditionsAndKeepsUnselectedRemovalsAsContext() throws {
        // В чанке 1 выбрана только строка "e".
        let patch = try #require(
            try PatchBuilder.patch(for: diff, selecting: [DiffLineID(hunk: 1, line: 2)], direction: .stage))
        #expect(patch.text.hasSuffix("""
            @@ -4 +4,2 @@
             d
            +e
            \\ No newline at end of file

            """))
    }

    @Test func stagingShiftsLaterHunksByEarlierDelta() throws {
        // Чанк 0: только добавление "B" (+1 строка), чанк 1 целиком.
        var selection: Set<DiffLineID> = [DiffLineID(hunk: 0, line: 2)]
        selection.formUnion(PatchBuilder.changeLines(ofHunk: 1, in: diff))
        let patch = try #require(try PatchBuilder.patch(for: diff, selecting: selection, direction: .stage))
        #expect(patch.text.contains("@@ -1,3 +1,4 @@ top\n a\n b\n+B\n c\n"))
        #expect(patch.text.contains("@@ -4 +5,2 @@\n-d\n+D\n+e\n"))
    }

    @Test func unstagingDropsUnselectedRemovalsAndKeepsUnselectedAdditionsAsContext() throws {
        // Снимаем с индекса только удаление "b".
        let patch = try #require(
            try PatchBuilder.patch(for: diff, selecting: [DiffLineID(hunk: 0, line: 1)], direction: .unstage))
        #expect(patch.reverse)
        #expect(patch.text.hasSuffix("@@ -1,4 +1,3 @@ top\n a\n-b\n B\n c\n"))
    }

    @Test func lastLineWithoutNewlineMustNotBeFollowed() throws {
        let file = FileDiff(
            oldPath: "f", newPath: "f", change: .modified, oldMode: "100644", newMode: "100644",
            hunks: [DiffHunk(oldStart: 1, oldCount: 1, newStart: 1, newCount: 1, lines: [
                DiffLine(.removed, "old", missingNewline: true), DiffLine(.added, "new", missingNewline: true),
            ])])
        // Только добавление: "old" без перевода строки оказался бы перед "new".
        #expect(throws: PatchBuilder.Failure.incompleteLastLine(hunk: 0)) {
            _ = try PatchBuilder.patch(for: file, selecting: [DiffLineID(hunk: 0, line: 1)], direction: .stage)
        }
        // Обе строки — корректная замена последней строки.
        let both = try #require(
            try PatchBuilder.patch(for: file, selecting: PatchBuilder.changeLines(ofHunk: 0, in: file), direction: .stage))
        #expect(both.text.hasSuffix("-old\n\\ No newline at end of file\n+new\n\\ No newline at end of file\n"))
        // Снятие с индекса только удаления: "new" остаётся последней строкой.
        #expect(try PatchBuilder.patch(for: file, selecting: [DiffLineID(hunk: 0, line: 0)], direction: .unstage) != nil)
    }

    @Test func marksHunksWithoutContext() throws {
        let zero = FileDiff(
            oldPath: "f", newPath: "f", change: .modified, oldMode: "100644", newMode: "100644",
            hunks: [DiffHunk(oldStart: 5, oldCount: 0, newStart: 6, newCount: 1, lines: [DiffLine(.added, "x")])])
        let patch = try #require(
            try PatchBuilder.patch(for: zero, selecting: [DiffLineID(hunk: 0, line: 0)], direction: .stage))
        #expect(patch.hasHunksWithoutContext)
        #expect(patch.text.hasSuffix("@@ -5,0 +6 @@\n+x\n"))
        let withContext = try #require(
            try PatchBuilder.patch(for: diff, selecting: PatchBuilder.changeLines(ofHunk: 0, in: diff), direction: .stage))
        #expect(!withContext.hasHunksWithoutContext)
    }

    @Test func nothingSelectedGivesNoPatch() throws {
        #expect(try PatchBuilder.patch(for: diff, selecting: [], direction: .stage) == nil)
        // Контекстная строка — не изменение.
        #expect(try PatchBuilder.patch(for: diff, selecting: [DiffLineID(hunk: 0, line: 0)], direction: .stage) == nil)
    }

    @Test func rejectsUnsupportedFilesAndUnknownLines() {
        for unsupported in [
            FileDiff(oldPath: nil, newPath: "n", change: .added),
            FileDiff(oldPath: "o", newPath: "n", change: .renamed),
            FileDiff(oldPath: "b", newPath: "b", change: .modified, isBinary: true),
            FileDiff(oldPath: "m", newPath: "m", change: .modified, oldMode: "100644", newMode: "100755"),
        ] {
            #expect(throws: PatchBuilder.Failure.self) {
                _ = try PatchBuilder.patch(for: unsupported, selecting: [], direction: .stage)
            }
        }
        #expect(throws: PatchBuilder.Failure.unknownLine(DiffLineID(hunk: 5, line: 0))) {
            _ = try PatchBuilder.patch(for: diff, selecting: [DiffLineID(hunk: 5, line: 0)], direction: .stage)
        }
    }

    @Test func quotesSpecialCharactersInPaths() throws {
        var special = diff
        special.oldPath = "tab\there \"q\".txt"
        special.newPath = special.oldPath
        let patch = try #require(
            try PatchBuilder.patch(for: special, selecting: PatchBuilder.changeLines(ofHunk: 0, in: special), direction: .stage))
        #expect(patch.text.hasPrefix(#"diff --git "a/tab\there \"q\".txt" "b/tab\there \"q\".txt""#))
    }

    @Test func preservesNonUTF8Bytes() throws {
        let latin1: [UInt8] = [0x63, 0x61, 0x66, 0xE9]  // "café" в Latin-1
        let file = FileDiff(
            oldPath: "f", newPath: "f", change: .modified,
            hunks: [DiffHunk(oldStart: 1, oldCount: 1, newStart: 1, newCount: 1, lines: [
                DiffLine(kind: .removed, bytes: [0x78]), DiffLine(kind: .added, bytes: latin1),
            ])])
        let patch = try #require(
            try PatchBuilder.patch(for: file, selecting: PatchBuilder.changeLines(ofHunk: 0, in: file), direction: .stage))
        #expect(patch.bytes.suffix(6) == ArraySlice([UInt8(ascii: "+")] + latin1 + [UInt8(ascii: "\n")]))
    }
}
