@testable import Core
import Testing

@MainActor
@Suite struct SymbolQueryTests {
    private func indexed(_ files: [(String, String)]) async -> (SymbolIndex, FakeSources) {
        let sources = FakeSources()
        for (path, text) in files { sources.set(RepoPath(path), text) }
        let index = makeIndex(sources)
        index.start()
        await index.settled()
        return (index, sources)
    }

    @Test func wordUnderCursor() {
        let text = "foo bar_1\nclass Baz"
        #expect(SymbolAtPosition.word(in: text, utf16Offset: 1) == SymbolWord(name: "foo", line: 1, column: 0))
        #expect(SymbolAtPosition.word(in: text, utf16Offset: 3) == SymbolWord(name: "foo", line: 1, column: 0))  // сразу после слова
        #expect(SymbolAtPosition.word(in: text, utf16Offset: 6)?.name == "bar_1")
        #expect(SymbolAtPosition.word(in: text, utf16Offset: 16) == SymbolWord(name: "Baz", line: 2, column: 6))
        #expect(SymbolAtPosition.word(in: "a  b", utf16Offset: 2) == nil)
        #expect(SymbolAtPosition.word(in: "$value = 1", utf16Offset: 3)?.name == "value")
        #expect(SymbolAtPosition.word(in: "12ab", utf16Offset: 1) == nil)
        #expect(SymbolAtPosition.word(in: "x", utf16Offset: 9) == nil)
    }

    @Test func referenceResolvesToDefinitionsRankedByProximity() async {
        let (index, _) = await indexed([
            ("src/a/use.fake", "ref class Foo\n"),
            ("src/a/near.fake", "def class Foo\n"),
            ("src/b/far.fake", "def class Foo\n"),
            ("src/a/use2.fake", "def class Foo\n"),
            ("zzz/other.fake", "def function Foo\n"),  // другой вид — не кандидат
        ])
        let text = "ref class Foo\n"
        let lookup = await index.declarations(in: "src/a/use.fake", text: text, utf16Offset: 12)
        #expect(lookup?.showUsages == false)
        #expect(lookup?.declarations.map(\.path) == ["src/a/near.fake", "src/a/use2.fake", "src/b/far.fake"])
    }

    @Test func sameFileBeatsSameDirectory() {
        let origin = SymbolOccurrence(name: "A", kind: .class, role: .reference, path: "d/x.fake", line: 1, column: 0)
        func def(_ p: String) -> SymbolOccurrence {
            SymbolOccurrence(name: "A", kind: .class, role: .definition, path: RepoPath(p), line: 1, column: 0)
        }
        let ranked = SymbolRanking.rank([def("z.fake"), def("d/y.fake"), def("d/x.fake")], from: origin, originPath: "d/x.fake")
        #expect(ranked.map(\.path) == ["d/x.fake", "d/y.fake", "z.fake"])
    }

    @Test func sameContainerBeatsOthers() {
        var origin = SymbolOccurrence(name: "m", kind: .method, role: .reference, path: "a/x.fake", line: 1, column: 0)
        origin.container = "App\\Models"
        func def(_ p: String, _ c: String) -> SymbolOccurrence {
            SymbolOccurrence(name: "m", kind: .method, role: .definition, path: RepoPath(p), line: 1, column: 0, container: c)
        }
        let ranked = SymbolRanking.rank([def("b/1.fake", "Other"), def("c/2.fake", "App\\Models")], from: origin, originPath: "a/x.fake")
        #expect(ranked.map(\.path) == ["c/2.fake", "b/1.fake"])
    }

    @Test func cursorOnDefinitionAsksForUsages() async {
        let (index, _) = await indexed([("a.fake", "def class Foo\n"), ("b.fake", "ref class Foo\nref class Foo\n")])
        let lookup = await index.declarations(in: "a.fake", text: "def class Foo\n", utf16Offset: 11)
        #expect(lookup?.showUsages == true)
        let definition = lookup!.declarations[0]
        let usages = await index.usages(of: definition)
        #expect(usages.map(\.line) == [1, 2])
        #expect(usages.allSatisfy { $0.path == "b.fake" })
    }

    @Test func usagesRespectKinds() async {
        let (index, _) = await indexed([
            ("a.fake", "def method run\n"),
            ("b.fake", "ref function run\nref class run\nref method run\n"),
        ])
        let def = SymbolOccurrence(name: "run", kind: .method, role: .definition, path: "a.fake", line: 1, column: 11)
        let usages = await index.usages(of: def)
        #expect(usages.map(\.kind) == [.function, .method])
    }

    @Test func unknownOccurrenceFallsBackToNameLookup() async {
        let (index, _) = await indexed([("a.fake", "def class Foo\n"), ("c.fake", "def function Foo\n")])
        let lookup = await index.declarations(in: "x.txt", text: "Foo", utf16Offset: 1)
        #expect(lookup?.origin == nil)
        #expect(lookup?.declarations.count == 2)
    }

    @Test func currentFileDefinitionsComeFromEditorText() async {
        let (index, _) = await indexed([("a.fake", "def function run\n"), ("b.fake", "def function run\n")])
        // Несохранённая правка: определение сдвинулось на строку 3, и в файле появилась новая функция.
        let text = "\n\ndef function run\nref function run\ndef function fresh\nref function fresh\n"
        let run = await index.declarations(in: "a.fake", text: text, utf16Offset: (text as NSStringLike).offset(line: 4, in: 14))
        #expect(run?.declarations.map { "\($0.path):\($0.line)" } == ["a.fake:3", "b.fake:1"])
        let fresh = await index.declarations(in: "a.fake", text: text, utf16Offset: (text as NSStringLike).offset(line: 6, in: 14))
        #expect(fresh?.declarations.map(\.line) == [5])
    }

    @Test func noWordMeansNoLookup() async {
        let (index, _) = await indexed([])
        #expect(await index.declarations(in: "a.fake", text: "  ", utf16Offset: 1) == nil)
    }

    @Test func localVariableResolvesInsideItsScopeOnly() async {
        let (index, _) = await indexed([("a.fake", "")])
        let text = """
        def variable x 1-4
        ref variable x 1-4
        ref variable x 1-4
        ref variable x 1-4
        def variable x 6-9
        ref variable x 6-9
        """
        let ref = await index.declarations(in: "a.fake", text: text, utf16Offset: (text as NSStringLike).offset(line: 3, in: 14))
        #expect(ref?.declarations.map(\.line) == [1])
        #expect(ref?.showUsages == false)
        let second = await index.declarations(in: "a.fake", text: text, utf16Offset: (text as NSStringLike).offset(line: 6, in: 14))
        #expect(second?.declarations.map(\.line) == [5])
        let onDefinition = await index.declarations(in: "a.fake", text: text, utf16Offset: (text as NSStringLike).offset(line: 1, in: 14))
        #expect(onDefinition?.showUsages == true)
        let usages = await index.usages(of: onDefinition!.declarations[0], fileText: text)
        #expect(usages.map(\.line) == [2, 3, 4])
    }

    @Test func localVariablesAreNotGlobalDefinitions() async {
        let (index, _) = await indexed([("a.fake", "def variable x 1-3\n")])
        let found = await index.searchSymbols("x")
        #expect(found.isEmpty)
    }

    @Test func symbolSearchRanksExactPrefixSubstringSubsequence() async {
        let (index, _) = await indexed([
            ("a.fake", "def class UserController\ndef class User\ndef function getUser\ndef class UnrelatedSomeEntity\n"),
        ])
        let names = await index.searchSymbols("user").map(\.symbol.name)
        #expect(names == ["User", "UserController", "getUser"])
        let fuzzy = await index.searchSymbols("usc").map(\.symbol.name)
        #expect(fuzzy.first == "UserController")
    }

    @Test func searchScoringBasics() {
        #expect(SymbolSearchScoring.match(name: "Foo", query: "foo")!.score > SymbolSearchScoring.match(name: "FooBar", query: "foo")!.score)
        #expect(SymbolSearchScoring.match(name: "FooBar", query: "foo")!.score > SymbolSearchScoring.match(name: "xFoo", query: "foo")!.score)
        #expect(SymbolSearchScoring.match(name: "xFoo", query: "foo")!.score > SymbolSearchScoring.match(name: "fxoxo", query: "foo")!.score)
        #expect(SymbolSearchScoring.match(name: "abc", query: "z") == nil)
        #expect(SymbolSearchScoring.match(name: "FooBar", query: "fb")?.offsets == [0, 3])
    }

    @Test func kindCompatibility() {
        #expect(SymbolKind.canResolve(reference: .method, definition: .function))
        #expect(SymbolKind.canResolve(reference: .class, definition: .interface))
        #expect(!SymbolKind.canResolve(reference: .class, definition: .method))
        #expect(SymbolKind.class.usageKinds.contains(.type))
    }

    @Test func groupingByPath() {
        let items = [
            SymbolOccurrence(name: "a", kind: .class, role: .reference, path: "b.fake", line: 3, column: 0),
            SymbolOccurrence(name: "a", kind: .class, role: .reference, path: "a.fake", line: 9, column: 0),
            SymbolOccurrence(name: "a", kind: .class, role: .reference, path: "b.fake", line: 1, column: 0),
        ]
        let groups = items.groupedByPath()
        #expect(groups.map(\.path) == ["a.fake", "b.fake"])
        #expect(groups[1].items.map(\.line) == [1, 3])
    }
}

/// Помощник теста: UTF-16 смещение колонки в строке (строки с единицы).
private protocol NSStringLike { func offset(line: Int, in column: Int) -> Int }
extension String: NSStringLike {
    fileprivate func offset(line: Int, in column: Int) -> Int {
        let lines = split(separator: "\n", omittingEmptySubsequences: false)
        let before = lines.prefix(line - 1).reduce(0) { $0 + $1.utf16.count + 1 }
        return before + column
    }
}

struct SymbolWordRangeTests {
    @Test func wordRangeRequiresPointerInsideWord() {
        let text = "a = fooBar_1(x);"
        #expect(SymbolAtPosition.wordRange(in: text, utf16Offset: 4) == 4 ..< 12)
        #expect(SymbolAtPosition.wordRange(in: text, utf16Offset: 11) == 4 ..< 12)
        // Сразу после слова, на пробеле, за концом текста — нет.
        #expect(SymbolAtPosition.wordRange(in: text, utf16Offset: 12) == nil)
        #expect(SymbolAtPosition.wordRange(in: text, utf16Offset: 1) == nil)
        #expect(SymbolAtPosition.wordRange(in: text, utf16Offset: 99) == nil)
        #expect(SymbolAtPosition.wordRange(in: "x 42", utf16Offset: 3) == nil)
        #expect(SymbolAtPosition.wordRange(in: "é name", utf16Offset: 3) == 2 ..< 6)
    }
}
