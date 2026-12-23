// swift-tools-version: 6.0
// MeatProxyIDE — модули по Clean Architecture. Зависимости направлены только внутрь:
//   MeatProxyIDE (Main, composition root) → UI, Git, Hosting, FileSystem, Syntax → Core
// Core не зависит ни от чего (ни AppKit, ни SwiftUI, ни Foundation-процессов).
import PackageDescription

let package = Package(
    name: "MeatProxyIDE",
    platforms: [.macOS("27.0")],
    products: [
        .executable(name: "MeatProxyIDE", targets: ["MeatProxyIDE"]),
    ],
    dependencies: [
        // Эмулятор терминала (VT100/xterm, pty) для встроенного терминала; только для UI.
        .package(url: "https://github.com/migueldeicaza/SwiftTerm", from: "1.99.6"),
        // Подсветка синтаксиса: tree-sitter и грамматики; только для адаптера Syntax.
        // Версии грамматик закреплены: у css 0.25, javascript 0.25, python 0.25 и yaml 0.7.2
        // манифест ищет src/scanner.c относительно cwd и теряет внешний сканер при сборке.
        // SQL: в тегах нет сгенерированного parser.c, он есть в ветке gh-pages (v0.3.13).
        .package(url: "https://github.com/tree-sitter/swift-tree-sitter", from: "0.25.0"),
        .package(url: "https://github.com/tree-sitter/tree-sitter", .upToNextMinor(from: "0.25.0")),
        .package(url: "https://github.com/tree-sitter/tree-sitter-php", exact: "0.25.2"),
        .package(url: "https://github.com/tree-sitter/tree-sitter-typescript", exact: "0.23.2"),
        .package(url: "https://github.com/tree-sitter/tree-sitter-javascript", exact: "0.23.1"),
        .package(url: "https://github.com/tree-sitter/tree-sitter-html", exact: "0.23.2"),
        .package(url: "https://github.com/tree-sitter/tree-sitter-css", exact: "0.23.2"),
        .package(url: "https://github.com/tree-sitter/tree-sitter-rust", exact: "0.24.2"),
        .package(url: "https://github.com/tree-sitter/tree-sitter-go", exact: "0.25.0"),
        .package(url: "https://github.com/tree-sitter/tree-sitter-python", exact: "0.23.6"),
        .package(url: "https://github.com/alex-pinkus/tree-sitter-swift", exact: "0.7.4-with-generated-files"),
        .package(url: "https://github.com/DerekStride/tree-sitter-sql", revision: "2d088525f3f986108d969dab526a0d7129281e24"),
        .package(url: "https://github.com/tree-sitter-grammars/tree-sitter-yaml", exact: "0.7.0"),
        .package(url: "https://github.com/tree-sitter-grammars/tree-sitter-markdown", exact: "0.5.4"),
        .package(url: "https://github.com/tree-sitter/tree-sitter-bash", exact: "0.25.1"),
        .package(url: "https://github.com/tree-sitter/tree-sitter-json", exact: "0.24.8"),
        .package(url: "https://github.com/tree-sitter/tree-sitter-java", exact: "0.23.5"),
        .package(url: "https://github.com/tree-sitter/tree-sitter-c-sharp", exact: "0.23.1"),
        .package(url: "https://github.com/tree-sitter-grammars/tree-sitter-xml", exact: "0.7.0"),
        .package(url: "https://github.com/tree-sitter-grammars/tree-sitter-toml", exact: "0.7.0"),
    ],
    targets: [
        // Внутренний круг: модель и правила, без фреймворков UI и без git.
        .target(name: "Core"),
        // Адаптер git CLI: реализует порты Core.
        .target(name: "Git", dependencies: ["Core"]),
        // Адаптер хостингов (GitHub, GitLab): токены gh/glab и Keychain, HTTP API.
        .target(name: "Hosting", dependencies: ["Core"]),
        // Адаптер файловой системы (FSEvents, чтение файлов): реализует порты Core.
        .target(name: "FileSystem", dependencies: ["Core"]),
        // Вендорная грамматика dotenv (C): у upstream-пакета манифест не подключает внешний сканер.
        .target(name: "TreeSitterDotenv", path: "Sources/TreeSitterDotenv", exclude: ["README.md", "LICENSE", "queries"],
            publicHeadersPath: "include", cSettings: [.headerSearchPath(".")]),
        // Вендорная грамматика Makefile (C): у upstream нет Package.swift.
        .target(name: "TreeSitterMake", path: "Sources/TreeSitterMake", exclude: ["README.md", "LICENSE", "queries"],
            publicHeadersPath: "include", cSettings: [.headerSearchPath(".")]),
        // Вендорная грамматика gitignore (C): у upstream нет Package.swift.
        .target(name: "TreeSitterGitignore", path: "Sources/TreeSitterGitignore", exclude: ["README.md", "LICENSE", "queries"],
            publicHeadersPath: "include", cSettings: [.headerSearchPath(".")]),
        // Адаптер подсветки синтаксиса (tree-sitter): реализует порт Core `SyntaxHighlighting`.
        .target(name: "Syntax", dependencies: [
            "Core",
            .product(name: "SwiftTreeSitter", package: "swift-tree-sitter"),
            .product(name: "TreeSitter", package: "tree-sitter"),
            .product(name: "TreeSitterPHP", package: "tree-sitter-php"),
            .product(name: "TreeSitterTypeScript", package: "tree-sitter-typescript"),
            .product(name: "TreeSitterJavaScript", package: "tree-sitter-javascript"),
            .product(name: "TreeSitterHTML", package: "tree-sitter-html"),
            .product(name: "TreeSitterCSS", package: "tree-sitter-css"),
            .product(name: "TreeSitterRust", package: "tree-sitter-rust"),
            .product(name: "TreeSitterGo", package: "tree-sitter-go"),
            .product(name: "TreeSitterPython", package: "tree-sitter-python"),
            .product(name: "TreeSitterSwift", package: "tree-sitter-swift"),
            .product(name: "TreeSitterSql", package: "tree-sitter-sql"),
            .product(name: "TreeSitterYAML", package: "tree-sitter-yaml"),
            .product(name: "TreeSitterMarkdown", package: "tree-sitter-markdown"),
            .product(name: "TreeSitterBash", package: "tree-sitter-bash"),
            .product(name: "TreeSitterJSON", package: "tree-sitter-json"),
            .product(name: "TreeSitterJava", package: "tree-sitter-java"),
            .product(name: "TreeSitterCSharp", package: "tree-sitter-c-sharp"),
            .product(name: "TreeSitterXML", package: "tree-sitter-xml"),
            .product(name: "TreeSitterTOML", package: "tree-sitter-toml"),
            "TreeSitterDotenv",
            "TreeSitterGitignore",
            "TreeSitterMake",
        ]),
        // Адаптер хранилища индекса символов (SQLite3 системной библиотеки): реализует порты Core.
        .target(name: "SymbolStore", dependencies: ["Core"]),
        // Адаптер рисования схем mermaid (невидимый WKWebView): реализует порт Core `DiagramRendering`.
        .target(name: "Diagrams", dependencies: ["Core"]),
        // Доставка: AppKit/SwiftUI, видит только Core.
        .target(name: "UI", dependencies: [
            "Core",
            .product(name: "SwiftTerm", package: "SwiftTerm"),
        ]),
        // Main: сборка конкретных реализаций и точка входа приложения.
        .executableTarget(name: "MeatProxyIDE", dependencies: ["Core", "Git", "Hosting", "UI", "FileSystem", "Syntax", "SymbolStore", "Diagrams"]),
        .testTarget(name: "CoreTests", dependencies: ["Core"]),
        .testTarget(name: "GitTests", dependencies: ["Git", "Core"]),
        .testTarget(name: "HostingTests", dependencies: ["Hosting", "Core"]),
        .testTarget(name: "UITests", dependencies: ["UI", "Core"]),
        .testTarget(name: "FileSystemTests", dependencies: ["FileSystem", "Git", "Core"]),
        .testTarget(name: "SyntaxTests", dependencies: ["Syntax", "Core"]),
        .testTarget(name: "DiagramsTests", dependencies: ["Diagrams", "Core"]),
        .testTarget(name: "SymbolStoreTests", dependencies: ["SymbolStore", "Core"]),
    ]
)
