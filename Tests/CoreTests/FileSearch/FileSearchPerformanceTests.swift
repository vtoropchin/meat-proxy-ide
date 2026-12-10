import Testing

@testable import Core

/// Критерий задачи: на репозитории из 50 000 файлов результат появляется быстрее 100 мс на
/// каждый введённый символ. Приложение собирается в release (`make app`), поэтому критерий
/// проверяет `swift test -c release --filter FileSearchPerformanceTests` (порог 100 мс). В
/// debug (`make test`) код без оптимизаций в десятки раз медленнее: там порог 1 с ловит только
/// регрессию сложности (например, полную сортировку или выделение памяти на каждый путь).
@Suite("File search performance")
struct FileSearchPerformanceTests {
    /// Детерминированные пути, похожие на реальный проект: вложенные каталоги, camelCase, расширения.
    static func syntheticPaths(count: Int) -> [RepoPath] {
        let roots = ["Sources", "Tests", "docs", "scripts", "Resources", "vendor/third_party"]
        let modules = ["Core", "UI", "Git", "Hosting", "FileSystem", "Editor", "Terminal", "Commit", "Search", "Diff"]
        let parts = ["Main", "Window", "Controller", "View", "Model", "Repository", "Index", "Parser", "Search",
            "File", "Commit", "Panel", "Tree", "Status", "Branch", "Remote", "Token", "Theme", "Layout", "Command"]
        let extensions = ["swift", "md", "json", "sh", "txt", "yml"]
        var state: UInt64 = 0x9E37_79B9_7F4A_7C15
        func next(_ bound: Int) -> Int {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int((state >> 33) % UInt64(bound))
        }
        return (0 ..< count).map { n in
            let depth = 1 + next(4)
            var components = [roots[next(roots.count)], modules[next(modules.count)]]
            for _ in 0 ..< depth { components.append(parts[next(parts.count)].lowercased() + "\(next(50))") }
            let name = parts[next(parts.count)] + parts[next(parts.count)] + parts[next(parts.count)] + "\(n)"
            components.append(name + "." + extensions[next(extensions.count)])
            return RepoPath(components.joined(separator: "/"))
        }
    }

    #if DEBUG
    static let budget = Duration.seconds(1)
    #else
    static let budget = Duration.milliseconds(100)
    #endif

    @Test("Typing a query over 50k files stays under 100 ms per keystroke")
    func typingOver50kFiles() {
        let index = FileSearchIndex(paths: Self.syntheticPaths(count: 50_000))
        let clock = ContinuousClock()
        for query in ["mainwindowcontroller", "srccoreidx", "ui/panel", "zzzq"] {
            var previous: FileSearchResult?
            var slowest = Duration.zero
            for length in 1 ... query.count {
                let prefix = String(query.prefix(length))
                let start = clock.now
                let result = index.search(prefix, refining: previous)
                let elapsed = clock.now - start
                slowest = max(slowest, elapsed)
                previous = result
            }
            print("file search 50k «\(query)»: slowest keystroke \(slowest)")
            #expect(slowest < Self.budget, "query \(query): slowest keystroke \(slowest)")
        }
    }
}
