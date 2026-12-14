/// Браузер открыть не удалось.
public struct WebBrowserError: Error, Equatable, Sendable {
    public var message: String

    public init(message: String) {
        self.message = message
    }
}

/// Браузеры системы: список установленных и открытие файла (реализация — Main).
@MainActor
public protocol WebBrowserOpening {
    /// Приложения, умеющие открывать https, в любом порядке.
    func installedBrowsers() -> [WebBrowser]
    /// Открыть файл с диска (`file://`); `browser == nil` — браузер по умолчанию.
    func open(fileAtPath path: String, in browser: WebBrowser?) async throws(WebBrowserError)
}
