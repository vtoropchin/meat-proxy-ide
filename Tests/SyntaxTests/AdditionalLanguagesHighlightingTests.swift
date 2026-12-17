import Core
import Testing
@testable import Syntax

/// Класс участка, полностью покрывающего `token` внутри первого вхождения `context`.
private func kind(of token: String, in context: String, text: String, spans: [SyntaxSpan]) -> SyntaxKind? {
    guard let outer = text.range(of: context), let inner = text.range(of: token, range: outer) else { return nil }
    let start = text.utf16.distance(from: text.startIndex, to: inner.lowerBound)
    let end = start + token.utf16.count
    return spans.first { $0.range.lowerBound <= start && $0.range.upperBound >= end }?.kind
}

private func expectKind(
    _ expected: SyntaxKind?, of token: String, in context: String, text: String, path: RepoPath,
    sourceLocation: SourceLocation = #_sourceLocation
) async {
    let spans = await TreeSitterHighlighter().highlight(text, path: path)
    #expect(text.contains(context), "no \(context) in sample", sourceLocation: sourceLocation)
    let actual = kind(of: token, in: context, text: text, spans: spans)
    #expect(actual == expected, "\(context): \(token) → \(String(describing: actual))", sourceLocation: sourceLocation)
}

@Suite struct AdditionalLanguageRecognitionTests {
    @Test(arguments: [
        ("package.json", SyntaxLanguage.json), ("tsconfig.jsonc", .json), ("scene.3dc", .json), ("DATA.JSON", .json),
        ("pom.xml", .xml), ("icon.svg", .xml), ("Info.plist", .xml), ("schema.xsd", .xml),
        ("page.xsl", .xml), ("page.xslt", .xml), ("Support/ICON.SVG", .xml),
        ("Cargo.toml", .toml), ("a/b.TOML", .toml),
        ("Main.java", .java), ("src/App.JAVA", .java),
        ("Program.cs", .csharp), ("build.csx", .csharp), ("A.CS", .csharp),
        (".gitignore", .gitignore), ("sub/.gitignore", .gitignore), (".dockerignore", .gitignore),
        (".GitIgnore", .gitignore),
        ("default.asp", .html), ("INDEX.ASP", .html),
    ])
    func recognizes(name: String, language: SyntaxLanguage) {
        #expect(SyntaxLanguage(path: RepoPath(name)) == language)
    }

    @Test(arguments: ["gitignore.txt", "dockerignore", "my.gitignore.bak", "json", "toml", "notes.aspx.bak"])
    func leavesOtherNames(name: String) {
        #expect(SyntaxLanguage(path: RepoPath(name)) == nil)
    }
}

@Suite struct JSONHighlightingTests {
    static let sample = """
        // settings
        {
          "name": "demo",
          "count": 42,
          "debug": true,
          "path": "a\\nb",
          "none": null,
          "items": ["x", -1.5]
        }

        """

    @Test(arguments: [
        ("// settings", "// settings", SyntaxKind.comment),
        ("\"name\"", "\"name\":", .property),
        ("\"demo\"", "\"demo\"", .string),
        ("42", "42,", .number),
        ("true", "true,", .keyword),
        ("null", "null,", .keyword),
        ("\\n", "a\\nb", .string),
        ("\"x\"", "[\"x\"", .string),
        ("-1.5", "-1.5", .number),
    ])
    func colorsTokens(token: String, context: String, expected: SyntaxKind) async {
        await expectKind(expected, of: token, in: context, text: Self.sample, path: "settings.jsonc")
    }
}

@Suite struct XMLHighlightingTests {
    static let sample = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <!-- icon -->
        <svg xmlns="http://www.w3.org/2000/svg" width='16'>
          <path d="M0 0L16 16"/>
          <text>a &amp; b</text>
        </svg>

        """

    @Test(arguments: [
        ("xml", "<?xml", SyntaxKind.keyword),
        ("version", "version=", .property),
        ("1.0", "\"1.0\"", .number),
        ("DOCTYPE", "<!DOCTYPE", .keyword),
        ("<!-- icon -->", "<!-- icon -->", .comment),
        ("svg", "<svg ", .keyword),
        ("svg", "</svg>", .keyword),
        ("path", "<path ", .keyword),
        ("width", "width=", .property),
        ("\"M0 0L16 16\"", "\"M0 0L16 16\"", .string),
        ("'16'", "'16'", .string),
        ("&amp;", "&amp;", .keyword),
    ])
    func colorsTokens(token: String, context: String, expected: SyntaxKind) async {
        await expectKind(expected, of: token, in: context, text: Self.sample, path: "icon.svg")
    }
}

@Suite struct TOMLHighlightingTests {
    static let sample = """
        # manifest
        title = "demo"
        [package.meta]
        name = 'app'
        count = 3
        ratio = 0.5
        debug = false
        released = 2026-12-17
        deps.serde = { version = "1" }
        [[bin]]
        "quoted key" = [1, 2]

        """

    @Test(arguments: [
        ("# manifest", "# manifest", SyntaxKind.comment),
        ("title", "title =", .property),
        ("\"demo\"", "\"demo\"", .string),
        ("package", "[package.", .type),
        ("meta", ".meta]", .type),
        ("name", "name =", .property),
        ("'app'", "'app'", .string),
        ("3", "= 3", .number),
        ("0.5", "0.5", .number),
        ("false", "false", .keyword),
        ("2026-12-17", "2026-12-17", .number),
        ("serde", ".serde", .property),
        ("version", "{ version", .property),
        ("bin", "[[bin]]", .type),
        ("\"quoted key\"", "\"quoted key\"", .property),
        ("=", "count =", .operator),
    ])
    func colorsTokens(token: String, context: String, expected: SyntaxKind) async {
        await expectKind(expected, of: token, in: context, text: Self.sample, path: "Cargo.toml")
    }
}

@Suite struct JavaHighlightingTests {
    static let sample = """
        package demo;

        import java.util.List;

        /** Doc */
        @Deprecated
        public class Greeter {
            static final int MAX_SIZE = 10;
            // note
            public String greet(List<String> names) {
                if (names == null) return "none\\n";
                char c = 'x';
                return String.valueOf(this.count(names));
            }
        }

        """

    @Test(arguments: [
        ("package", "package demo", SyntaxKind.keyword),
        ("import", "import java", .keyword),
        ("/** Doc */", "/** Doc */", .comment),
        ("Deprecated", "@Deprecated", .attribute),
        ("public", "public class", .keyword),
        ("Greeter", "class Greeter", .type),
        ("int", "final int", .keyword),
        ("MAX_SIZE", "int MAX_SIZE", .constant),
        ("10", "= 10", .number),
        ("// note", "// note", .comment),
        ("greet", "String greet(", .function),
        ("String", "public String", .type),
        ("null", "== null", .keyword),
        ("\"none", "\"none", .string),
        ("'x'", "'x'", .string),
        ("valueOf", ".valueOf(", .function),
        ("this", "this.count", .keyword),
    ])
    func colorsTokens(token: String, context: String, expected: SyntaxKind) async {
        await expectKind(expected, of: token, in: context, text: Self.sample, path: "Greeter.java")
    }
}

@Suite struct CSharpHighlightingTests {
    static let sample = """
        using System;

        namespace Demo
        {
            /* block */
            [Serializable]
            public class Greeter
            {
                private readonly int count = 42;
                // note
                public string Greet(Person person)
                {
                    if (person == null) return "none";
                    var c = 'x';
                    Console.WriteLine($"hi {person}");
                    return @"raw";
                }
            }
        }

        """

    @Test(arguments: [
        ("using", "using System", SyntaxKind.keyword),
        ("namespace", "namespace Demo", .keyword),
        ("/* block */", "/* block */", .comment),
        ("Serializable", "[Serializable]", .attribute),
        ("public", "public class", .keyword),
        ("Greeter", "class Greeter", .type),
        ("readonly", "readonly int", .keyword),
        ("int", "readonly int", .keyword),
        ("42", "= 42", .number),
        ("// note", "// note", .comment),
        ("Greet", "string Greet(", .function),
        ("Person", "(Person person", .type),
        ("null", "== null", .keyword),
        ("\"none\"", "\"none\"", .string),
        ("'x'", "'x'", .string),
        ("WriteLine", ".WriteLine(", .function),
        ("hi ", "\"hi {", .string),
        ("@\"raw\"", "@\"raw\"", .string),
    ])
    func colorsTokens(token: String, context: String, expected: SyntaxKind) async {
        await expectKind(expected, of: token, in: context, text: Self.sample, path: "Greeter.cs")
    }
}

@Suite struct GitignoreHighlightingTests {
    static let sample = """
        # build output
        /build/
        *.log
        !keep.log
        docs/**/tmp
        file?.[ch]

        """

    @Test(arguments: [
        ("# build output", "# build output", SyntaxKind.comment),
        ("build", "/build/", .string),
        ("/", "/build", .operator),
        ("*", "*.log", .constant),
        ("log", "*.log", .string),
        ("!", "!keep", .keyword),
        ("keep", "!keep", .string),
        ("**", "/**/", .constant),
        ("?", "file?", .constant),
        ("[ch]", "[ch]", .constant),
    ])
    func colorsTokens(token: String, context: String, expected: SyntaxKind) async {
        await expectKind(expected, of: token, in: context, text: Self.sample, path: ".gitignore")
    }

    @Test func dockerignoreIsColored() async {
        await expectKind(.comment, of: "# ctx", in: "# ctx", text: "# ctx\nnode_modules\n", path: ".dockerignore")
    }

    @Test func fileWithoutTrailingNewlineKeepsColors() async {
        let text = "# c\n*.log\n!keep.log"
        await expectKind(.comment, of: "# c", in: "# c", text: text, path: ".gitignore")
        await expectKind(.constant, of: "*", in: "*.log", text: text, path: ".gitignore")
        await expectKind(.keyword, of: "!", in: "!keep", text: text, path: ".gitignore")
        await expectKind(.string, of: "log", in: "keep.log", text: text, path: ".gitignore")
    }

    @Test func crlfLines() async {
        let text = "# c\r\n*.log\r\nbuild\r\n"
        await expectKind(.string, of: "build", in: "build", text: text, path: ".gitignore")
    }
}

/// `.asp` разбирается грамматикой HTML.
@Suite struct ASPHighlightingTests {
    @Test func colorsMarkup() async {
        let text = "<!-- page --><div class=\"a\">hi</div>\n"
        await expectKind(.keyword, of: "div", in: "<div", text: text, path: "default.asp")
        await expectKind(.comment, of: "<!-- page -->", in: "<!-- page -->", text: text, path: "default.asp")
    }
}
