import AppKit
import Core

/// Браузеры системы через `NSWorkspace`: приложения, открывающие https. Список читается один
/// раз за запуск, чтобы меню View, дерево проекта и панель иконок совпадали.
@MainActor
final class WorkspaceWebBrowsers: WebBrowserOpening {
    /// Любой https-адрес: по нему система отбирает браузеры. Ничего не открывается.
    private static let probe = URL(string: "https://example.com")!

    private let workspace = NSWorkspace.shared
    private lazy var applications: [(browser: WebBrowser, url: URL)] = workspace
        .urlsForApplications(toOpen: Self.probe)
        .compactMap { url in
            guard let id = Bundle(url: url)?.bundleIdentifier else { return nil }
            var name = FileManager.default.displayName(atPath: url.path)
            if name.hasSuffix(".app") { name.removeLast(4) }
            return (WebBrowser(id: id, name: name), url)
        }

    func installedBrowsers() -> [WebBrowser] {
        applications.map(\.browser)
    }

    func open(fileAtPath path: String, in browser: WebBrowser?) async throws(WebBrowserError) {
        // Без явного приложения `open` отдал бы .html приложению по умолчанию для типа файла
        // (это может быть редактор), поэтому «по умолчанию» — браузер для https.
        let application: URL?
        if let browser {
            application = applications.first { $0.browser.id == browser.id }?.url
        } else {
            application = workspace.urlForApplication(toOpen: Self.probe)
        }
        guard let application else {
            throw WebBrowserError(message: "Браузер не найден")
        }
        do {
            _ = try await workspace.open(
                [URL(fileURLWithPath: path, isDirectory: false)], withApplicationAt: application,
                configuration: NSWorkspace.OpenConfiguration())
        } catch {
            throw WebBrowserError(message: error.localizedDescription)
        }
    }
}
