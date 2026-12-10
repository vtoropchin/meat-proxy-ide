import Core
import SwiftTreeSitter
import TreeSitterCSS
import TreeSitterGo
import TreeSitterHTML
import TreeSitterJavaScript
import TreeSitterMarkdown
import TreeSitterMarkdownInline
import TreeSitterPHP
import TreeSitterPython
import TreeSitterRust
import TreeSitterSql
import TreeSitterSwift
import TreeSitterTSX
import TreeSitterTypeScript
import TreeSitterYAML

/// Язык файла для подсветки: грамматика tree-sitter и её запрос подсветки.
enum SyntaxLanguage: CaseIterable, Sendable {
    case php, typescript, tsx, javascript, html, css, rust, go, python, swift, sql, yaml, markdown
    /// Внутристрочная разметка Markdown (выделение, ссылки, код): разбирается внутри `inline`
    /// узлов блочной грамматики, сама по расширению файла не выбирается.
    case markdownInline

    /// Язык по имени файла; `nil` — подсветки нет.
    init?(path: RepoPath) {
        let name = path.rawValue.split(separator: "/").last.map(String.init) ?? path.rawValue
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return nil }
        switch name[name.index(after: dot)...].lowercased() {
        case "php", "phtml", "php3", "php4", "php5", "phpt": self = .php
        case "ts", "mts", "cts": self = .typescript
        case "tsx": self = .tsx
        case "js", "mjs", "cjs", "jsx": self = .javascript
        case "html", "htm", "xhtml": self = .html
        case "css": self = .css
        case "rs": self = .rust
        case "go": self = .go
        case "py", "pyi", "pyw": self = .python
        case "swift": self = .swift
        case "sql": self = .sql
        case "yml", "yaml": self = .yaml
        case "md", "markdown", "mdown", "mkd": self = .markdown
        default: return nil
        }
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
