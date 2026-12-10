import Core
import Testing
import Syntax

private struct MemoryFiles: TextFileAccess {
    let files: [RepoPath: String]

    func read(_ path: RepoPath, maxBytes: Int) async throws(EditorFileError) -> FileReadResult {
        guard let text = files[path] else { throw EditorFileError(kind: .notFound, message: "missing") }
        return .content(Array(text.utf8))
    }

    func write(_ bytes: [UInt8], to path: RepoPath) async throws(EditorFileError) {}
}

/// Связка, которую собирает Main: сессия редактора отдаёт текст вкладки в tree-sitter и
/// получает раскраску; после правки буфера — раскраску нового текста.
@MainActor
@Suite struct EditorSessionHighlightingTests {
    @Test func sessionHighlightsOpenTabAndFollowsEdits() async throws {
        let session = EditorSession(
            files: MemoryFiles(files: ["main.py": "def run():\n    return 1\n"]), baseline: nil,
            highlighter: TreeSitterHighlighter())
        await session.open("main.py")
        let document = try #require(session.document(for: "main.py"))

        let first = try #require(await session.highlights(for: "main.py"))
        #expect(first.contains(SyntaxSpan(range: 0..<3, kind: .keyword)))  // def

        var buffer = "# note\ndef run():\n    return 1\n"
        document.textSource = { buffer }
        let edited = try #require(await session.highlights(for: "main.py"))
        #expect(edited.contains(SyntaxSpan(range: 0..<6, kind: .comment)))
        #expect(edited.contains(SyntaxSpan(range: 7..<10, kind: .keyword)))
        buffer += "x = 'v'\n"
        let appended = try #require(await session.highlights(for: "main.py"))
        let start = buffer.utf16.count - 4
        #expect(appended.contains(SyntaxSpan(range: start..<(start + 3), kind: .string)))
    }
}
