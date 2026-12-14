import Core
import Foundation
import Testing
@testable import Syntax

/// Подсветка Makefile: распознавание имён и окраска характерных лексем настоящей грамматикой.
@Suite struct MakefileHighlightingTests {
    static let sample = """
        # build
        include config.mk
        APP_NAME := demo
        export OUT = build/$(APP_NAME)
        ifeq ($(DEBUG),1)
        MODE = "debug"
        endif
        define HELP
        usage text
        endef

        .PHONY: all clean
        all: $(OUT)
        $(OUT): main.c util.c
        \t@echo "$@ from $<"
        \t$(CC) -o $@ $^
        clean:
        \trm -rf build

        """

    /// Класс участка, полностью покрывающего `token` внутри первого вхождения `context`.
    private func kind(of token: String, in context: String, text: String, spans: [SyntaxSpan]) -> SyntaxKind? {
        guard let outer = text.range(of: context), let inner = text.range(of: token, range: outer) else { return nil }
        let start = text.utf16.distance(from: text.startIndex, to: inner.lowerBound)
        let end = start + token.utf16.count
        return spans.first { $0.range.lowerBound <= start && $0.range.upperBound >= end }?.kind
    }

    @Test(arguments: [
        ("# build", "# build", SyntaxKind.comment),
        ("include", "include config", .keyword),
        ("APP_NAME", "APP_NAME :=", .constant),
        ("demo", ":= demo", .string),
        ("export", "export OUT", .keyword),
        ("APP_NAME", "$(APP_NAME)", .constant),
        ("ifeq", "ifeq (", .keyword),
        ("DEBUG", "$(DEBUG)", .constant),
        ("\"debug\"", "= \"debug\"", .string),
        ("endif", "endif", .keyword),
        ("define", "define HELP", .keyword),
        ("endef", "endef", .keyword),
        ("all", "all: $(OUT)", .function),
        ("clean", "\nclean:", .function),
        (".PHONY", ".PHONY:", .function),
        ("$@", "-o $@", .constant),
        ("$<", "from $<", .constant),
        ("$^", "$@ $^", .constant),
    ])
    func colorsTokens(token: String, context: String, expected: SyntaxKind) async {
        let spans = await TreeSitterHighlighter().highlight(Self.sample, path: "Makefile")
        let actual = kind(of: token, in: context, text: Self.sample, spans: spans)
        #expect(actual == expected, "\(context): \(token) → \(String(describing: actual))")
    }

    @Test(arguments: [
        "Makefile", "makefile", "MAKEFILE", "GNUmakefile", "BSDmakefile", "src/Makefile",
        "rules.mk", "rules.mak", "rules.make", "RULES.MK",
    ])
    func recognizesMakefiles(name: String) {
        #expect(SyntaxLanguage(path: RepoPath(name)) == .make)
    }

    @Test(arguments: ["Makefile.swift", "Makefile.md", "cmake.txt", "mk"])
    func leavesOtherNames(name: String) {
        #expect(SyntaxLanguage(path: RepoPath(name)) != .make)
    }

    @Test func fileWithoutTrailingNewlineKeepsColors() async {
        let text = "# c\nall: dep\n\techo hi"
        let spans = await TreeSitterHighlighter().highlight(text, path: "Makefile")
        #expect(kind(of: "# c", in: "# c", text: text, spans: spans) == .comment)
        #expect(kind(of: "all", in: "all:", text: text, spans: spans) == .function)
    }
}
