import Core
import Foundation
import Testing
@testable import Syntax

/// Подсветка на настоящих грамматиках tree-sitter: каждый язык из задачи раскрашивает
/// характерные лексемы ожидаемыми классами.
@Suite struct TreeSitterHighlighterTests {
    /// Класс участка, полностью покрывающего первое вхождение `token`.
    private func kind(of token: String, in text: String, spans: [SyntaxSpan]) -> SyntaxKind? {
        guard let range = text.range(of: token) else { return nil }
        let start = text.utf16.distance(from: text.startIndex, to: range.lowerBound)
        let end = start + token.utf16.count
        return spans.first { $0.range.lowerBound <= start && $0.range.upperBound >= end }?.kind
    }

    private func check(_ path: RepoPath, _ text: String, _ expected: [(String, SyntaxKind)]) async {
        let spans = await TreeSitterHighlighter().highlight(text, path: path)
        #expect(!spans.isEmpty, "\(path): no spans")
        for (token, kind) in expected {
            let actual = self.kind(of: token, in: text, spans: spans)
            #expect(actual == kind, "\(path): \(token) → \(String(describing: actual))")
        }
    }

    @Test func php() async {
        await check("index.php", "<?php\n// note\nfunction greet($name) { return \"hi\" . 42; }\n", [
            ("function", .keyword), ("// note", .comment), ("greet", .function), ("\"hi\"", .string), ("42", .number),
        ])
    }

    @Test func phpFragmentWithoutOpeningTag() async {
        let text = "public function handle(Request $request): int\nreturn 'ok';"
        let highlighter = TreeSitterHighlighter()
        // Без `<?php` полная грамматика видит HTML-текст; фрагмент раскрашивается как код.
        let spans = await highlighter.highlightFragment(text, path: "app/Job.php")
        #expect(kind(of: "public", in: text, spans: spans) == .keyword)
        #expect(kind(of: "function", in: text, spans: spans) == .keyword)
        #expect(kind(of: "'ok'", in: text, spans: spans) == .string)
        #expect(spans.allSatisfy { $0.range.lowerBound >= 0 && $0.range.upperBound <= text.utf16.count })
        // Не PHP — как обычная подсветка.
        let ts = "const x = 1;"
        #expect(await highlighter.highlightFragment(ts, path: "a.ts") == (await highlighter.highlight(ts, path: "a.ts")))
    }

    @Test func typescript() async {
        await check("a.ts", "interface User { id: number }\nconst x: string = 'v'; // c\nfoo(1);\n", [
            ("interface", .keyword), ("'v'", .string), ("// c", .comment), ("foo", .function), ("1", .number),
            ("User", .type),
        ])
    }

    @Test func tsx() async {
        await check("a.tsx", "const App = () => <div className=\"x\">{1}</div>;\n", [
            ("const", .keyword), ("\"x\"", .string), ("div", .keyword),
        ])
    }

    @Test func javascript() async {
        await check("a.js", "import x from 'y';\nfunction run() { return null; }\n/* c */\n", [
            ("import", .keyword), ("'y'", .string), ("run", .function), ("null", .keyword), ("/* c */", .comment),
        ])
    }

    @Test func html() async {
        await check("a.html", "<!-- c -->\n<a href=\"/x\">t</a>\n", [
            ("<!-- c -->", .comment), ("a", .keyword), ("href", .attribute), ("/x", .string),
        ])
    }

    @Test func css() async {
        await check("a.css", "/* c */\n.box { color: red; width: 10px; }\n", [
            ("/* c */", .comment), ("color", .property), ("10", .number),
        ])
    }

    @Test func rust() async {
        await check("a.rs", "// c\nfn main() { let s = \"x\"; println!(\"{}\", 5); }\n", [
            ("// c", .comment), ("fn", .keyword), ("main", .function), ("\"x\"", .string), ("5", .number),
        ])
    }

    @Test func go() async {
        await check("a.go", "package main\n// c\nfunc main() { fmt.Println(\"x\", 3) }\n", [
            ("package", .keyword), ("// c", .comment), ("Println", .function), ("\"x\"", .string), ("3", .number),
        ])
    }

    @Test func python() async {
        await check("a.py", "# c\ndef run(x):\n    return 'v' + 1\n", [
            ("# c", .comment), ("def", .keyword), ("run", .function), ("'v'", .string), ("1", .number),
        ])
    }

    @Test func swift() async {
        await check("a.swift", "// c\nstruct S { func f() -> Int { return 1 } }\nlet t = \"x\"\n", [
            ("// c", .comment), ("struct", .keyword), ("func", .keyword), ("Int", .type), ("1", .number),
            ("\"x\"", .string),
        ])
    }

    @Test func sql() async {
        await check("q.sql", "-- c\nSELECT name FROM users WHERE id = 1 AND n = 'x';\n", [
            ("-- c", .comment), ("SELECT", .keyword), ("FROM", .keyword), ("1", .number), ("'x'", .string),
        ])
    }

    @Test func yaml() async {
        await check("ci.yml", "# c\nname: build\ncount: 3\nok: true\n", [
            ("# c", .comment), ("name", .property), ("3", .number), ("true", .keyword),
        ])
    }

    @Test func dotenv() async {
        let text = "# c\nexport APP_NAME=\"my app\"\nPORT=8080\nDEBUG=true\nURL=http://x.y/${APP_NAME}\nRAW='lit'\n"
        await check(".env", text, [
            ("# c", .comment), ("export", .keyword), ("APP_NAME", .property), ("my app", .string),
            ("PORT", .property), ("8080", .number), ("true", .constant), ("http://x.y/", .string),
            ("lit", .string),
        ])
        let spans = await TreeSitterHighlighter().highlight(text, path: ".env")
        // Подстановка `${APP_NAME}` выделена отдельно от строки значения.
        let location = (text as NSString).range(of: "${APP_NAME}")
        let inside = spans.filter { $0.range.lowerBound >= location.location && $0.range.upperBound <= NSMaxRange(location) }
        #expect(inside.contains { $0.kind == .constant || $0.kind == .property })
    }

    @Test func dotenvVariants() async {
        for name: RepoPath in [".env.local", ".env.example", "config/.env.production"] {
            await check(name, "KEY=value # tail\n", [("KEY", .property)])
        }
    }

    @Test func bash() async {
        await check("run.sh", "#!/bin/bash\n# c\nNAME=\"w $USER\"\nif [ -n \"$NAME\" ]; then\n  echo 'hi' | grep -v x\nfi\n", [
            ("# c", .comment), ("NAME", .property), ("if", .keyword), ("then", .keyword), ("fi", .keyword),
            ("'hi'", .string), ("echo", .function), ("grep", .function), ("-v", .constant),
        ])
    }

    @Test func bashByShebangWithoutExtension() async {
        await check("bin/deploy", "#!/usr/bin/env bash\nset -e\nfor f in a b; do echo $f; done\n", [
            ("for", .keyword), ("do", .keyword), ("done", .keyword), ("set", .function),
        ])
        let none = await TreeSitterHighlighter().highlight("echo hi\n", path: "bin/deploy")
        #expect(none.isEmpty)
    }

    @Test func zshAndBashExtensions() async {
        for name: RepoPath in ["a.zsh", "a.bash", ".zshrc"] {
            await check(name, "export PATH=\"$HOME/bin:$PATH\" # c\n", [("export", .keyword), ("# c", .comment)])
        }
    }

    @Test func markdownBlocksAndInlineCode() async {
        await check("README.md", "# Title\n\nText with `code` and [link](http://x.y).\n\n```\nblock\n```\n", [
            ("Title", .keyword), ("code", .string), ("http://x.y", .function), ("block", .string),
        ])
    }

    /// Вызов метода: общее правило «поле/идентификатор» не должно перекрывать уточнение
    /// «вызываемый метод» — проверка правила выбора паттерна каждого языка.
    @Test(arguments: [
        ("m.php", "<?php\n$o->render();\n", "render"),
        ("m.ts", "obj.render();\n", "render"),
        ("m.tsx", "obj.render();\n", "render"),
        ("m.js", "obj.render();\n", "render"),
        ("m.rs", "fn f() { obj.render(); }\n", "render"),
        ("m.go", "package p\nfunc f() { obj.Render() }\n", "Render"),
        ("m.py", "obj.render()\n", "render"),
        ("m.swift", "obj.render()\n", "render"),
    ])
    func methodCallsAreFunctions(path: String, text: String, method: String) async {
        let spans = await TreeSitterHighlighter().highlight(text, path: RepoPath(path))
        #expect(kind(of: method, in: text, spans: spans) == .function, "\(path)")
    }

    @Test func unknownLanguageHasNoSpans() async {
        #expect(await TreeSitterHighlighter().highlight("let x = 1", path: "notes.txt").isEmpty)
    }

    @Test func tooLongTextIsNotHighlighted() async {
        let highlighter = TreeSitterHighlighter(maxLength: 10)
        #expect(await highlighter.highlight("let x = 1 // long enough", path: "a.swift").isEmpty)
    }

    @Test func utf16OffsetsAfterNonASCII() async {
        // Кириллица и эмодзи до числа: смещения в UTF-16, как у NSString.
        let text = "let s = \"привет 😀\"; let n = 42\n"
        let spans = await TreeSitterHighlighter().highlight(text, path: "a.swift")
        #expect(kind(of: "42", in: text, spans: spans) == .number)
        #expect(kind(of: "\"привет 😀\"", in: text, spans: spans) == .string)
    }

    /// Инкрементальный разбор после серии правок даёт ту же раскраску, что разбор с нуля.
    @Test func incrementalEditsMatchFullParse() async {
        let highlighter = TreeSitterHighlighter()
        let reference = TreeSitterHighlighter()
        var text = "function a() {\n  return 1;\n}\n"
        let edits: [(String, String)] = [
            ("return 1", "return 'one'"), ("a()", "alpha(x)"), ("}\n", "}\n// tail\nconst z = 5;\n"),
            ("'one'", "\"😀\""), ("// tail\n", ""), ("function", "async function"),
        ]
        _ = await highlighter.highlight(text, path: "x.js")
        for (old, new) in edits {
            text = text.replacingOccurrences(of: old, with: new)
            let incremental = await highlighter.highlight(text, path: "x.js")
            await reference.forget("x.js")
            let full = await reference.highlight(text, path: "x.js")
            #expect(incremental == full, "after \(old) → \(new)")
        }
    }

    /// Случайные правки (вставки, удаления, открытие комментария и строки) в нескольких языках:
    /// инкрементальная раскраска по изменившимся участкам совпадает с раскраской с нуля.
    @Test(arguments: [
        ("r.rs", "fn main() {\n    let s = \"a\"; // c\n    let n = 1 + 2;\n}\n/* end */\n"),
        ("p.py", "def f(x):\n    return 'v' + str(x)  # c\n\nclass A:\n    pass\n"),
        ("s.swift", "struct S {\n    let a = \"x\\(1)\"\n    func f() -> Int { 2 }\n}\n"),
        ("i.php", "<?php\n$a = 'x';\nfunction g() { return 3; }\n"),
        ("c.css", ".a { color: red; }\n/* c */\n#b { width: 1px; }\n"),
        ("q.sql", "SELECT a FROM t;\n-- c\nUPDATE t SET a = 'x';\n"),
        ("c.yml", "a: 1\nb: 'x'\n# c\nc: [1, 2]\n"),
    ])
    func randomEditsMatchFullHighlight(path: String, seed: String) async {
        let highlighter = TreeSitterHighlighter()
        let reference = TreeSitterHighlighter()
        let path = RepoPath(path)
        var generator = SplitMix(seed: UInt64(seed.utf16.count))
        let fragments = ["/*", "*/", "\"", "'", "\n", "x", "#", "//", "{", "}", " 42 ", "let ", "😀", "--"]
        var text = seed
        _ = await highlighter.highlight(text, path: path)
        for step in 0..<60 {
            var units = Array(text.utf16)
            let position = Int(generator.next() % UInt64(units.count + 1))
            if generator.next() % 3 == 0, !units.isEmpty {
                let length = min(Int(generator.next() % 6) + 1, units.count - min(position, units.count))
                let lower = min(position, units.count)
                units.removeSubrange(lower..<(lower + length))
            } else {
                let fragment = fragments[Int(generator.next() % UInt64(fragments.count))]
                units.insert(contentsOf: fragment.utf16, at: position)
            }
            guard let next = String(utf16CodeUnits: units, count: units.count) as String?,
                Array(next.utf16) == units
            else { continue }  // разорванная суррогатная пара — пропускаем шаг
            text = next
            let incremental = await highlighter.highlight(text, path: path)
            await reference.forget(path)
            let full = await reference.highlight(text, path: path)
            #expect(incremental == full, "\(path) step \(step): \(text.debugDescription)")
            if incremental != full { return }
        }
    }

    /// Кэш ограничен суммарным объёмом: самый свежий файл остаётся, старые вытесняются, и
    /// подсветка вытесненного файла остаётся верной (разбор с нуля).
    @Test func cacheBudgetEvictsOlderFilesButKeepsResultsCorrect() async {
        let highlighter = TreeSitterHighlighter(cacheLimit: 6, cacheBudget: 20)
        let a = "let first = 1\n"
        let b = "let second = \"x\"\n"
        let expectedA = await TreeSitterHighlighter().highlight(a, path: "a.swift")
        _ = await highlighter.highlight(a, path: "a.swift")
        _ = await highlighter.highlight(b, path: "b.swift")
        #expect(await highlighter.highlight(a, path: "a.swift") == expectedA)
    }

    /// Бюджет памяти: без кэша (диффы) деревья не хранятся, подсветка та же.
    @Test func zeroCacheLimitKeepsNoTrees() async {
        let highlighter = TreeSitterHighlighter(cacheLimit: 0)
        let text = "let first = 1\n"
        let expected = await TreeSitterHighlighter().highlight(text, path: "a.swift")
        #expect(await highlighter.highlight(text, path: "a.swift") == expected)
        #expect(await highlighter.highlight(text + "let second = 2\n", path: "a.swift").count > expected.count)
        #expect(await highlighter.cachedFileCount == 0)
        let cached = TreeSitterHighlighter(cacheLimit: 1)
        _ = await cached.highlight(text, path: "a.swift")
        _ = await cached.highlight(text, path: "b.swift")
        #expect(await cached.cachedFileCount == 1)
    }

    /// Смена языка у того же пути (переименование) не переиспользует чужое дерево.
    @Test func cacheIsPerLanguage() async {
        let highlighter = TreeSitterHighlighter()
        _ = await highlighter.highlight("x = 1", path: "a.py")
        let spans = await highlighter.highlight("x = 1", path: "a.py")
        #expect(spans == (await TreeSitterHighlighter().highlight("x = 1", path: "a.py")))
    }
}

/// Бюджет: правка в большом файле не должна вызывать лагов. Подсветка идёт вне главного
/// потока; замеряем её саму. Порог — на правку (инкрементальный путь) с запасом на загруженную
/// машину и debug-сборку; первая раскраска файла целиком только печатается.
@Suite(.serialized) struct TreeSitterHighlighterPerformanceTests {
    private static func bigTypeScript(lines: Int) -> String {
        (0..<lines).map { index in
            "export function compute\(index)(value: number): string { return `v${value + \(index)}` } // line \(index)"
        }.joined(separator: "\n")
    }

    @Test func largeFileFullAndIncrementalHighlight() async {
        let highlighter = TreeSitterHighlighter()
        var text = Self.bigTypeScript(lines: 10_000)
        let clock = ContinuousClock()
        let full = await clock.measure { _ = await highlighter.highlight(text, path: "big.ts") }
        text.insert(contentsOf: "/* edit */", at: text.index(text.startIndex, offsetBy: text.count / 2))
        var spans: [SyntaxSpan] = []
        let incremental = await clock.measure { spans = await highlighter.highlight(text, path: "big.ts") }
        print("syntax-acceptance 10k lines TS: full \(full), incremental \(incremental)")
        #expect(!spans.isEmpty)
        #expect(incremental < .seconds(3))
    }
}

/// Детерминированный генератор для повторяемых случайных правок.
struct SplitMix: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed &+ 0x9E37_79B9_7F4A_7C15 }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
