// swift-tools-version: 6.0
// MeatProxyIDE — модули по Clean Architecture. Зависимости направлены только внутрь:
//   MeatProxyIDE (Main, composition root) → UI, Git, Hosting, FileSystem → Core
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
        // Доставка: AppKit/SwiftUI, видит только Core.
        .target(name: "UI", dependencies: [
            "Core",
            .product(name: "SwiftTerm", package: "SwiftTerm"),
        ]),
        // Main: сборка конкретных реализаций и точка входа приложения.
        .executableTarget(name: "MeatProxyIDE", dependencies: ["Core", "Git", "Hosting", "UI", "FileSystem"]),
        .testTarget(name: "CoreTests", dependencies: ["Core"]),
        .testTarget(name: "GitTests", dependencies: ["Git", "Core"]),
        .testTarget(name: "HostingTests", dependencies: ["Hosting", "Core"]),
        .testTarget(name: "UITests", dependencies: ["UI", "Core"]),
        .testTarget(name: "FileSystemTests", dependencies: ["FileSystem", "Git", "Core"]),
    ]
)
