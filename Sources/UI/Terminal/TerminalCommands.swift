import AppKit
import Core

// Команда ⌥F12 регистрируется в реестре команд (`TerminalComposition.toggleCommand`, Main).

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
