/// Установленный браузер.
public struct WebBrowser: Hashable, Sendable, Identifiable {
    /// Bundle identifier приложения.
    public let id: String
    public let name: String

    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }

    /// Известные браузеры в порядке показа: Safari, Chrome, Firefox, Edge, Opera, Brave, Vivaldi,
    /// Arc, Yandex.
    public static let knownBrowserIDs = [
        "com.apple.Safari", "com.google.Chrome", "org.mozilla.firefox", "com.microsoft.edgemac",
        "com.operasoftware.Opera", "com.brave.Browser", "com.vivaldi.Vivaldi", "company.thebrowser.Browser",
        "ru.yandex.desktop.yandex-browser",
    ]

    /// Приложения, которые заявляют веб-ссылки и HTML, но браузерами не являются.
    public static let nonBrowserIDs: Set<String> = ["com.googlecode.iterm2"]

    /// Браузеры из приложений, открывающих https: нужны ещё http и .html, не из `nonBrowserIDs`;
    /// в порядке показа.
    public static func browsers(from candidates: [WebBrowserCandidate]) -> [WebBrowser] {
        ordered(
            candidates
                .filter { $0.opensHTTP && $0.opensHTML && !nonBrowserIDs.contains($0.browser.id) }
                .map(\.browser))
    }

    /// Известные — первыми в порядке `knownBrowserIDs`, прочие — по имени; одно приложение —
    /// один раз.
    public static func ordered(_ browsers: [WebBrowser]) -> [WebBrowser] {
        var seen: Set<String> = []
        let unique = browsers.filter { seen.insert($0.id).inserted }
        let rank = Dictionary(uniqueKeysWithValues: knownBrowserIDs.enumerated().map { ($1, $0) })
        return unique.sorted { left, right in
            let leftKey = (rank[left.id] ?? rank.count, left.name.lowercased(), left.id)
            let rightKey = (rank[right.id] ?? rank.count, right.name.lowercased(), right.id)
            return leftKey < rightKey
        }
    }
}

/// Приложение, открывающее https, и что ещё оно умеет открывать.
public struct WebBrowserCandidate: Hashable, Sendable {
    public let browser: WebBrowser
    public let opensHTTP: Bool
    public let opensHTML: Bool

    public init(browser: WebBrowser, opensHTTP: Bool, opensHTML: Bool) {
        self.browser = browser
        self.opensHTTP = opensHTTP
        self.opensHTML = opensHTML
    }
}
