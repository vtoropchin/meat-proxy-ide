import Foundation
import AppKit
import Core
import UniformTypeIdentifiers

/// Браузеры системы через `NSWorkspace`: приложения, открывающие https, и признаки, умеют ли они
/// http и .html (отбор браузеров — в Core). Список читается один раз за запуск, чтобы меню View,
/// дерево проекта и панель иконок совпадали.
@MainActor
final class WorkspaceWebBrowsers: WebBrowserOpening {
    /// Любой https-адрес: по нему система отбирает браузеры. Ничего не открывается.
    private static let probe = URL(string: "https://example.com")!

    private let workspace = NSWorkspace.shared
    private lazy var applications: [(candidate: WebBrowserCandidate, url: URL)] = {
        let http = bundleIDs(workspace.urlsForApplications(toOpen: URL(string: "http://example.com")!))
        let html = bundleIDs(workspace.urlsForApplications(toOpen: UTType.html))
        return workspace.urlsForApplications(toOpen: Self.probe).compactMap { url in
            guard let id = Bundle(url: url)?.bundleIdentifier else { return nil }
            var name = FileManager.default.displayName(atPath: url.path)
            if name.hasSuffix(".app") { name.removeLast(4) }
            let candidate = WebBrowserCandidate(
                browser: WebBrowser(id: id, name: name), opensHTTP: http.contains(id), opensHTML: html.contains(id))
            return (candidate, url)
        }
    }()

    func installedApplications() -> [WebBrowserCandidate] {
        applications.map(\.candidate)
    }

    private func bundleIDs(_ urls: [URL]) -> Set<String> {
        Set(urls.compactMap { Bundle(url: $0)?.bundleIdentifier })
    }

    func open(fileAtPath path: String, in browser: WebBrowser?) async throws(WebBrowserError) {
        // Без явного приложения `open` отдал бы .html приложению по умолчанию для типа файла
        // (это может быть редактор), поэтому «по умолчанию» — браузер для https.
        let application: URL?
        if let browser {
            application = applications.first { $0.candidate.browser.id == browser.id }?.url
        } else {
            application = workspace.urlForApplication(toOpen: Self.probe)
        }
        guard let application else {
            throw WebBrowserError(message: String(localized: "Browser not found", table: "Core", comment: "Open in Browser error"))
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
