import AppKit
import Core

/// Команда «Terminal» (⌥F12, как в keymap JetBrains macOS): View ▸ Tool Windows ▸ Terminal.
@MainActor
public enum TerminalCommands {
    /// Пункт меню; меню View и подменю Tool Windows создаются, если их ещё нет.
    public static func install(in mainMenu: NSMenu, windows: WindowManager) {
        install(in: mainMenu, target: windows)
    }

    /// `target` — получатель `toggleTerminal(_:)`; `nil` — по цепочке ответчиков (тесты).
    static func install(in mainMenu: NSMenu, target: AnyObject?) {
        let view = submenu(titled: "View", in: mainMenu, after: "Edit")
        let toolWindows = submenu(titled: "Tool Windows", in: view, after: nil)
        guard toolWindows.item(withTitle: "Terminal") == nil else { return }
        let item = NSMenuItem(
            title: "Terminal", action: #selector(WindowManager.toggleTerminal(_:)),
            keyEquivalent: String(UnicodeScalar(UInt16(NSF12FunctionKey)).map(Character.init) ?? " "))
        item.keyEquivalentModifierMask = [.option]
        item.target = target
        toolWindows.addItem(item)
    }

    private static func submenu(titled title: String, in menu: NSMenu, after previous: String?) -> NSMenu {
        if let existing = menu.item(withTitle: title)?.submenu { return existing }
        let host = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        let sub = NSMenu(title: title)
        host.submenu = sub
        if let previous, let index = menu.items.firstIndex(where: { $0.title == previous }) {
            menu.insertItem(host, at: index + 1)
        } else {
            menu.addItem(host)
        }
        return sub
    }
}

extension WindowManager {
    /// ⌥F12: терминал скрыт или открыта другая панель зоны — показать и отдать ему клавиатуру
    /// (вкладок нет — открыть новую);
    /// терминал виден, но фокус в другом месте — перевести фокус; терминал в фокусе — скрыть зону.
    @objc public func toggleTerminal(_ sender: Any?) {
        guard let window = keyProjectWindow else { return }
        let layout = window.context.layout
        let panel = window.window?.contentView.flatMap(TerminalPanelView.find(in:))
        if layout.isShowing(.terminal) {
            if let panel, !panel.hasKeyboardFocus {
                panel.activate()
            } else {
                window.togglePanel(.terminal)
            }
            return
        }
        window.showPanel(.terminal)
        // Панель добавляется в окно при обновлении раскладки; фокус — после него.
        DispatchQueue.main.async {
            window.window?.contentView.flatMap(TerminalPanelView.find(in:))?.activate()
        }
    }
}

extension TerminalPanelView {
    /// Панель терминала в иерархии вью окна.
    static func find(in view: NSView) -> TerminalPanelView? {
        if let panel = view as? TerminalPanelView { return panel }
        for subview in view.subviews {
            if let panel = find(in: subview) { return panel }
        }
        return nil
    }
}
