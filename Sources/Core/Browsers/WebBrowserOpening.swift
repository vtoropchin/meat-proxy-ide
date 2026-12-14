/// Браузер открыть не удалось.
public struct WebBrowserError: Error, Equatable, Sendable {
    public var message: String

    public init(message: String) {
        self.message = message
    }
}

/// Браузеры системы: приложения, способные быть браузером, и открытие файла (реализация — Main).
@MainActor
public protocol WebBrowserOpening {
    /// Приложения, открывающие https, в любом порядке; отбор и порядок — `WebBrowser.browsers`.
    func installedApplications() -> [WebBrowserCandidate]
    /// Открыть файл с диска (`file://`); `browser == nil` — браузер по умолчанию.
    func open(fileAtPath path: String, in browser: WebBrowser?) async throws(WebBrowserError)
}
