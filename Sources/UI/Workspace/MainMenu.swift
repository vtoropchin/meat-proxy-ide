import AppKit
import Core

/// Минимальное главное меню: выход, открытие и клонирование, правка текста, окна.
/// Полная раскладка JetBrains — отдельная задача; она расширяет или заменяет это меню.
@MainActor
public enum MainMenu {
    public static func make(product: ProductInfo, windows: WindowManager) -> NSMenu {
        let menu = NSMenu()

        let app = submenu(in: menu, title: product.name)
        app.addItem(withTitle: "Hide \(product.name)", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        app.addItem(.separator())
        app.addItem(withTitle: "Quit \(product.name)", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")

        let file = submenu(in: menu, title: "File")
        item(in: file, "Open…", #selector(WindowManager.openDocument(_:)), "o", target: windows)
        item(in: file, "Clone Repository…", #selector(WindowManager.cloneRepository(_:)), "", target: windows)
        item(in: file, "Welcome Screen", #selector(WindowManager.showWelcomeWindow(_:)), "", target: windows)
        file.addItem(.separator())
        file.addItem(withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")

        let edit = submenu(in: menu, title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")

        let window = submenu(in: menu, title: "Window")
        window.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        NSApp.windowsMenu = window

        return menu
    }

    private static func submenu(in menu: NSMenu, title: String) -> NSMenu {
        let host = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        let sub = NSMenu(title: title)
        host.submenu = sub
        menu.addItem(host)
        return sub
    }

    private static func item(in menu: NSMenu, _ title: String, _ action: Selector, _ key: String, target: AnyObject) {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = target
        menu.addItem(item)
    }
}
