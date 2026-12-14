import Core
import Testing
@testable import Syntax

@Suite struct CaptureClassTests {
    @Test func longestPrefixWins() {
        #expect(CaptureClass(captureName: "keyword.function") == .kind(.keyword))
        #expect(CaptureClass(captureName: "type.builtin") == .kind(.keyword))
        #expect(CaptureClass(captureName: "type") == .kind(.type))
        #expect(CaptureClass(captureName: "string.special.key") == .kind(.string))
        #expect(CaptureClass(captureName: "function.method.call") == .kind(.function))
        #expect(CaptureClass(captureName: "keyword.operator") == .kind(.keyword))
        #expect(CaptureClass(captureName: "operator") == .kind(.operator))
    }

    @Test func unknownCapturesArePlainAndServiceCapturesIgnored() {
        #expect(CaptureClass(captureName: "variable") == .plain)
        #expect(CaptureClass(captureName: "variable.parameter") == .plain)
        #expect(CaptureClass(captureName: "punctuation.bracket") == .plain)
        #expect(CaptureClass(captureName: "spell") == .ignored)
        #expect(CaptureClass(captureName: "embedded") == .ignored)
    }
}

@Suite struct HighlightResolverTests {
    private func capture(_ range: Range<Int>, _ pattern: Int, _ captureClass: CaptureClass) -> HighlightCapture {
        HighlightCapture(range: range, pattern: pattern, captureClass: captureClass)
    }

    @Test func sameNodeLastPatternWins() {
        var resolver = HighlightResolver(length: 5)
        resolver.apply([capture(0..<5, 7, .kind(.function)), capture(0..<5, 1, .kind(.type)), capture(0..<5, 0, .plain)])
        #expect(resolver.spans == [SyntaxSpan(range: 0..<5, kind: .function)])
    }

    @Test func sameNodeFirstPatternWinsWhenTheLanguageSaysSo() {
        var resolver = HighlightResolver(length: 5)
        resolver.apply([capture(0..<5, 7, .plain), capture(0..<5, 1, .kind(.function))], precedence: .firstPatternWins)
        #expect(resolver.spans == [SyntaxSpan(range: 0..<5, kind: .function)])
    }

    @Test func moreSpecificPatternWinsRegardlessOfOrder() {
        var resolver = HighlightResolver(length: 3)
        resolver.apply([
            HighlightCapture(range: 0..<3, pattern: 0, captureClass: .kind(.function), specificity: 3),
            HighlightCapture(range: 0..<3, pattern: 9, captureClass: .kind(.property), specificity: 2),
        ])
        #expect(resolver.spans == [SyntaxSpan(range: 0..<3, kind: .function)])
    }

    @Test func innerNodeOverridesOuterAndPlainCutsAHole() {
        // "a ${x} b" — строка с интерполяцией: переменная внутри показывается обычным цветом.
        var resolver = HighlightResolver(length: 10)
        resolver.apply(
            [capture(0..<10, 5, .kind(.string)), capture(4..<5, 9, .plain), capture(1..<2, 0, .kind(.keyword))])
        #expect(resolver.spans == [
            SyntaxSpan(range: 0..<1, kind: .string), SyntaxSpan(range: 1..<2, kind: .keyword),
            SyntaxSpan(range: 2..<4, kind: .string), SyntaxSpan(range: 5..<10, kind: .string),
        ])
    }

    @Test func injectionAddsColorWithoutErasing() {
        var resolver = HighlightResolver(length: 6)
        resolver.apply([capture(0..<6, 0, .kind(.keyword))])
        resolver.apply([capture(0..<6, 0, .plain), capture(2..<4, 1, .kind(.string))],
            plainOverrides: false)
        #expect(resolver.spans == [
            SyntaxSpan(range: 0..<2, kind: .keyword), SyntaxSpan(range: 2..<4, kind: .string),
            SyntaxSpan(range: 4..<6, kind: .keyword),
        ])
    }

    @Test func previousPaintIsShiftedByTheEditAndRepaintedWithinALimit() {
        var first = HighlightResolver(length: 8)
        first.apply([capture(0..<2, 0, .kind(.keyword)), capture(5..<8, 0, .kind(.string))])
        // Вставка двух единиц в позицию 3: хвост сдвигается, вставка — обычный текст.
        var second = HighlightResolver(previous: first.storage, edit: TextEdit(start: 3, oldEnd: 3, newEnd: 5))
        #expect(second.spans == [SyntaxSpan(range: 0..<2, kind: .keyword), SyntaxSpan(range: 7..<10, kind: .string)])
        // Узел, выходящий за участок, красит только внутри него.
        second.clear(2..<6)
        second.apply([capture(0..<10, 0, .kind(.comment))], limit: 2..<6)
        #expect(second.spans == [
            SyntaxSpan(range: 0..<2, kind: .keyword), SyntaxSpan(range: 2..<6, kind: .comment),
            SyntaxSpan(range: 7..<10, kind: .string),
        ])
    }

    @Test func capturesOutsideTheTextAreClamped() {
        var resolver = HighlightResolver(length: 3)
        resolver.apply([capture(2..<9, 0, .kind(.comment)), capture(-1..<1, 0, .kind(.number))])
        #expect(resolver.spans == [SyntaxSpan(range: 0..<1, kind: .number), SyntaxSpan(range: 2..<3, kind: .comment)])
    }
}

@Suite struct TextEditTests {
    private func units(_ text: String) -> [UInt16] { Array(text.utf16) }

    @Test func identicalTextsHaveNoEdit() {
        #expect(TextEdit(old: units("abc"), new: units("abc")) == nil)
    }

    @Test func insertionReplacementAndDeletion() {
        #expect(TextEdit(old: units("abcd"), new: units("abXcd")) == TextEdit(start: 2, oldEnd: 2, newEnd: 3))
        #expect(TextEdit(old: units("abcd"), new: units("aXYd")) == TextEdit(start: 1, oldEnd: 3, newEnd: 3))
        #expect(TextEdit(old: units("abcd"), new: units("ad")) == TextEdit(start: 1, oldEnd: 3, newEnd: 1))
        #expect(TextEdit(old: units(""), new: units("x")) == TextEdit(start: 0, oldEnd: 0, newEnd: 1))
    }

    @Test func repeatedCharactersDoNotOverlapPrefixAndSuffix() {
        // "aa" → "aaa": префикс 2, суффикс не может заходить в префикс.
        #expect(TextEdit(old: units("aa"), new: units("aaa")) == TextEdit(start: 2, oldEnd: 2, newEnd: 3))
    }

    @Test func surrogatePairsAreNotSplit() {
        // 😀 = D83D DE00, 😁 = D83D DE01: общий префикс заканчивается посреди пары.
        let edit = TextEdit(old: units("a😀b"), new: units("a😁b"))
        #expect(edit == TextEdit(start: 1, oldEnd: 3, newEnd: 3))
    }

    @Test func positionCountsRowsAndColumns() {
        let text = units("ab\ncde\nf")
        #expect(TextEdit.position(of: 0, in: text) == .init(row: 0, column: 0))
        #expect(TextEdit.position(of: 5, in: text) == .init(row: 1, column: 2))
        #expect(TextEdit.position(of: 7, in: text) == .init(row: 2, column: 0))
        #expect(TextEdit.position(of: 99, in: text) == .init(row: 2, column: 1))
    }
}

@Suite struct SyntaxLanguageTests {
    @Test func languageByExtension() {
        #expect(SyntaxLanguage(path: "src/index.php") == .php)
        #expect(SyntaxLanguage(path: "a/b.ts") == .typescript)
        #expect(SyntaxLanguage(path: "App.tsx") == .tsx)
        #expect(SyntaxLanguage(path: "x.mjs") == .javascript)
        #expect(SyntaxLanguage(path: "x.JSX") == .javascript)
        #expect(SyntaxLanguage(path: "index.html") == .html)
        #expect(SyntaxLanguage(path: "s.css") == .css)
        #expect(SyntaxLanguage(path: "main.rs") == .rust)
        #expect(SyntaxLanguage(path: "main.go") == .go)
        #expect(SyntaxLanguage(path: "x.py") == .python)
        #expect(SyntaxLanguage(path: "Package.swift") == .swift)
        #expect(SyntaxLanguage(path: "q.sql") == .sql)
        #expect(SyntaxLanguage(path: ".github/ci.yml") == .yaml)
        #expect(SyntaxLanguage(path: "README.md") == .markdown)
    }

    @Test func dotenvByName() {
        #expect(SyntaxLanguage(path: ".env") == .dotenv)
        #expect(SyntaxLanguage(path: ".env.local") == .dotenv)
        #expect(SyntaxLanguage(path: "app/.env.example") == .dotenv)
        #expect(SyntaxLanguage(path: ".env.production.local") == .dotenv)
        #expect(SyntaxLanguage(path: "prod.env") == .dotenv)
        #expect(SyntaxLanguage(path: "x/.ENV") == .dotenv)
        #expect(SyntaxLanguage(path: ".envrc") == nil)
        #expect(SyntaxLanguage(path: "environment.txt") == nil)
        #expect(SyntaxLanguage(path: "dir.env/file") == nil)
    }

    @Test func shellByExtensionAndName() {
        #expect(SyntaxLanguage(path: "run.sh") == .bash)
        #expect(SyntaxLanguage(path: "scripts/build.BASH") == .bash)
        #expect(SyntaxLanguage(path: "init.zsh") == .bash)
        #expect(SyntaxLanguage(path: ".bashrc") == .bash)
        #expect(SyntaxLanguage(path: "~/.zshrc") == .bash)
        #expect(SyntaxLanguage(path: ".bash_profile") == .bash)
        #expect(SyntaxLanguage(path: ".zshenv") == .bash)
        #expect(SyntaxLanguage(path: ".profile") == .bash)
    }

    @Test func shellByShebangOnlyWithoutKnownExtension() {
        #expect(SyntaxLanguage(path: "bin/deploy", text: "#!/bin/sh\necho hi\n") == .bash)
        #expect(SyntaxLanguage(path: "deploy", text: "#!/bin/bash -e\n") == .bash)
        #expect(SyntaxLanguage(path: "deploy", text: "#!/usr/bin/env bash\n") == .bash)
        #expect(SyntaxLanguage(path: "deploy", text: "#!/usr/bin/env -S bash -eu\n") == .bash)
        #expect(SyntaxLanguage(path: "deploy", text: "#! /usr/bin/zsh\n") == .bash)
        #expect(SyntaxLanguage(path: "deploy", text: "#!/usr/bin/env zsh") == .bash)
        #expect(SyntaxLanguage(path: "deploy.run", text: "#!/bin/sh\n") == .bash)
        #expect(SyntaxLanguage(path: "deploy", text: "#!/usr/bin/env python3\n") == nil)
        #expect(SyntaxLanguage(path: "deploy", text: "#!/bin/shell-x\n") == nil)
        #expect(SyntaxLanguage(path: "deploy", text: "echo\n#!/bin/sh\n") == nil)
        #expect(SyntaxLanguage(path: "deploy", text: "") == nil)
        // Известное расширение сильнее shebang.
        #expect(SyntaxLanguage(path: "x.py", text: "#!/bin/sh\n") == .python)
    }

    @Test func unknownOrHiddenFilesHaveNoLanguage() {
        #expect(SyntaxLanguage(path: "Dockerfile") == nil)
        #expect(SyntaxLanguage(path: ".gitignore") == nil)
        #expect(SyntaxLanguage(path: "dir.ts/file") == nil)
        #expect(SyntaxLanguage(path: "notes.txt") == nil)
    }
}

@Suite struct PatternDepthTests {
    private func depth(_ text: String) -> Int { LanguageEngineDepth.depth(text) }

    @Test func depthIgnoresAlternativesStringsAndComments() {
        #expect(depth("(identifier) @variable") == 1)
        #expect(depth("(attribute attribute: (identifier) @property)") == 2)
        #expect(depth("[\n (a)\n (b)\n (c)\n] @string") == 1)
        #expect(depth("((identifier) @c (#match? @c \"^(A|B)$\"))") == 2)
        #expect(depth("; (((comment)))\n(x)") == 1)
        #expect(depth("\"(\" @punctuation") == 0)
    }
}
