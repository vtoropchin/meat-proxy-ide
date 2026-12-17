import Core
import SwiftTreeSitter
import TreeSitterBash
import TreeSitterCSharp
import TreeSitterCSS
import TreeSitterDotenv
import TreeSitterGitignore
import TreeSitterGo
import TreeSitterHTML
import TreeSitterJava
import TreeSitterJavaScript
import TreeSitterJSON
import TreeSitterMake
import TreeSitterMarkdown
import TreeSitterMarkdownInline
import TreeSitterPHP
import TreeSitterPython
import TreeSitterRust
import TreeSitterSql
import TreeSitterSwift
import TreeSitterTOML
import TreeSitterTSX
import TreeSitterTypeScript
import TreeSitterXML
import TreeSitterYAML

/// Язык файла для подсветки: грамматика tree-sitter и её запрос подсветки.
enum SyntaxLanguage: CaseIterable, Sendable {
    case php, typescript, tsx, javascript, html, css, rust, go, python, swift, sql, yaml, markdown, bash, dotenv, make
    case json, xml, toml, java, csharp, gitignore
    /// Внутристрочная разметка Markdown (выделение, ссылки, код): разбирается внутри `inline`
    /// узлов блочной грамматики, сама по расширению файла не выбирается.
    case markdownInline

    /// Язык по имени файла, а для файла без известного расширения — по shebang первой строки
    /// `text`; `nil` — подсветки нет.
    init?(path: RepoPath, text: String = "") {
        let name = path.rawValue.split(separator: "/").last.map(String.init) ?? path.rawValue
        if let language = Self.language(byName: name) {
            self = language
        } else if Self.hasShellShebang(text) {
            self = .bash
        } else {
            return nil
        }
    }

    private static func language(byName name: String) -> SyntaxLanguage? {
        if let dot = name.lastIndex(of: "."), dot != name.startIndex,
            let language = language(byExtension: name[name.index(after: dot)...].lowercased())
        {
            return language
        }
        let lower = name.lowercased()
        // `.env`, `.env.local`, `.env.example`…; `.envrc` — уже скрипт direnv, не dotenv.
        if lower == ".env" || lower.hasPrefix(".env.") { return .dotenv }
        if makefileNames.contains(lower) { return .make }
        if lower == ".gitignore" || lower == ".dockerignore" { return .gitignore }
        return shellDotfiles.contains(lower) ? .bash : nil
    }

    private static func language(byExtension ext: String) -> SyntaxLanguage? {
        switch ext {
        case "php", "phtml", "php3", "php4", "php5", "phpt": .php
        case "ts", "mts", "cts": .typescript
        case "tsx": .tsx
        case "js", "mjs", "cjs", "jsx": .javascript
        case "html", "htm", "xhtml", "asp": .html
        case "css": .css
        case "rs": .rust
        case "go": .go
        case "py", "pyi", "pyw": .python
        case "swift": .swift
        case "sql": .sql
        case "yml", "yaml": .yaml
        case "md", "markdown", "mdown", "mkd": .markdown
        case "sh", "bash", "zsh": .bash
        case "env": .dotenv
        case "mk", "mak", "make": .make
        case "json", "jsonc", "3dc": .json
        case "xml", "svg", "plist", "xsd", "xsl", "xslt": .xml
        case "toml": .toml
        case "java": .java
        case "cs", "csx": .csharp
        default: nil
        }
    }

    /// Имена make-файлов без расширения (в нижнем регистре).
    private static let makefileNames: Set<String> = ["makefile", "gnumakefile", "bsdmakefile"]

    /// Файлы настройки оболочек без расширения.
    private static let shellDotfiles: Set<String> = [
        ".bashrc", ".bash_profile", ".bash_login", ".bash_logout", ".bash_aliases",
        ".zshrc", ".zshenv", ".zprofile", ".zlogin", ".zlogout", ".profile",
    ]

    private static let shellInterpreters: Set<String> = ["sh", "bash", "zsh", "dash", "ash", "ksh"]

    /// Первая строка — `#!` интерпретатора оболочки (`/bin/sh`, `/usr/bin/env bash`, `env -S zsh -e`).
    private static func hasShellShebang(_ text: String) -> Bool {
        let head = String(decoding: text.utf8.prefix(200), as: UTF8.self)
        guard head.hasPrefix("#!") else { return false }
        let line = head.dropFirst(2).prefix { $0 != "\n" && $0 != "\r" }
        let words = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
        guard let first = words.first else { return false }
        var program = first.split(separator: "/").last.map(String.init) ?? String(first)
        if program == "env" {
            // Опции и присваивания `env` пропускаем: `env -S bash -eu`, `env FOO=1 bash`.
            let target = words.dropFirst().first { !$0.hasPrefix("-") && !$0.contains("=") }
            program = target.flatMap { $0.split(separator: "/").last.map(String.init) } ?? ""
        }
        return shellInterpreters.contains(program)
    }

    /// Указатель на грамматику (C API tree-sitter).
    var grammar: OpaquePointer {
        switch self {
        case .php: tree_sitter_php()
        case .typescript: tree_sitter_typescript()
        case .tsx: tree_sitter_tsx()
        case .javascript: tree_sitter_javascript()
        case .html: tree_sitter_html()
        case .css: tree_sitter_css()
        case .rust: tree_sitter_rust()
        case .go: tree_sitter_go()
        case .python: tree_sitter_python()
        case .swift: tree_sitter_swift()
        case .sql: tree_sitter_sql()
        case .yaml: tree_sitter_yaml()
        case .markdown: tree_sitter_markdown()
        case .bash: tree_sitter_bash()
        case .dotenv: tree_sitter_dotenv()
        case .make: tree_sitter_make()
        case .json: tree_sitter_json()
        case .xml: tree_sitter_xml()
        case .toml: tree_sitter_toml()
        case .java: tree_sitter_java()
        case .csharp: tree_sitter_c_sharp()
        case .gitignore: tree_sitter_gitignore()
        case .markdownInline: tree_sitter_markdown_inline()
        }
    }

    var highlightQuery: String {
        switch self {
        case .php: HighlightQueries.php
        case .typescript: HighlightQueries.typescript
        case .tsx: HighlightQueries.tsx
        case .javascript: HighlightQueries.javascript
        case .html: HighlightQueries.html
        case .css: HighlightQueries.css
        case .rust: HighlightQueries.rust
        case .go: HighlightQueries.go
        case .python: HighlightQueries.python
        case .swift: HighlightQueries.swift
        case .sql: HighlightQueries.sql
        case .yaml: HighlightQueries.yaml
        case .markdown: HighlightQueries.markdown
        case .bash: HighlightQueries.bash
        case .dotenv: HighlightQueries.dotenv
        case .make: HighlightQueries.make
        case .json: HighlightQueries.json
        case .xml: HighlightQueries.xml
        case .toml: HighlightQueries.toml
        case .java: HighlightQueries.java
        case .csharp: HighlightQueries.csharp
        case .gitignore: HighlightQueries.gitignore
        case .markdownInline: HighlightQueries.markdownInline
        }
    }

    /// Правило выбора паттерна для одного узла: по тому, как написан запрос языка.
    var precedence: CapturePrecedence {
        self == .go ? .firstPatternWins : .lastPatternWins
    }

    /// Язык, разбираемый внутри узлов этого языка (`узел`, язык), если есть.
    var inlineInjection: (nodeType: String, language: SyntaxLanguage)? {
        self == .markdown ? ("inline", .markdownInline) : nil
    }
}
