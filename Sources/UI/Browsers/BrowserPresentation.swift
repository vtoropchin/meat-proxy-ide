import AppKit
import Core

/// Иконка приложения браузера (по bundle identifier); нет приложения — значок глобуса.
@MainActor
enum BrowserIcon {
    static let size = NSSize(width: 16, height: 16)

    static func image(for browser: WebBrowser) -> NSImage {
        let workspace = NSWorkspace.shared
        let icon = workspace.urlForApplication(withBundleIdentifier: browser.id)
            .map { workspace.icon(forFile: $0.path) }
            ?? NSImage(systemSymbolName: "globe", accessibilityDescription: browser.name)
            ?? NSImage()
        icon.size = size
        return icon
    }
}

/// Сообщение о том, почему файл не открылся в браузере.
enum BrowserFailureText {
    static func title(_ failure: OpenInBrowser.Failure) -> String {
        switch failure {
        case .changedOnDisk(let path), .notSaved(let path, _), .openFailed(let path, _):
            String(localized: "Couldn’t open “\(path.fileName)” in the browser", table: "UIWorkspace", comment: "Alert title; %@ is a file name")
        }
    }

    static func message(_ failure: OpenInBrowser.Failure) -> String {
        switch failure {
        case .changedOnDisk:
            String(localized: "The file was changed on disk, and the tab has unsaved changes. Choose a version in the banner above the editor.", table: "UIWorkspace", comment: "Alert text")
        case .notSaved(_, let reason): String(localized: "Changes not saved: \(reason)", table: "UIWorkspace", comment: "Alert text; %@ is the error")
        case .openFailed(_, let reason): reason
        }
    }
}

/// Диалог ошибки: лист окна `window`, без окна — модальный.
@MainActor
enum BrowserFailureAlert {
    static func show(_ failure: OpenInBrowser.Failure, in window: NSWindow?) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = BrowserFailureText.title(failure)
        alert.informativeText = BrowserFailureText.message(failure)
        if let window {
            alert.beginSheetModal(for: window)
        } else {
            alert.runModal()
        }
    }
}
