import AppKit
import Core

// Go to Declaration (⌘B, ⌘-щелчок) и Find Usages (⌥F7) из вкладки редактора: текст берётся из
// буфера вкладки (в том числе несохранённый), курсор — смещение в UTF-16.
extension EditorPane {
    private var symbolNavigation: SymbolNavigation? { projectContext?.symbolNavigation }

    /// Экранная точка под кареткой: меню выбора определения открывается рядом.
    private func caretScreenPoint() -> NSPoint {
        let rect = textView.firstRect(forCharacterRange: textView.selectedRange(), actualRange: nil)
        return NSPoint(x: rect.minX, y: rect.minY)
    }

    @objc func editorGoToDeclaration(_ sender: Any?) {
        goToDeclaration(atUTF16Offset: textView.selectedRange().location, anchor: caretScreenPoint())
    }

    @objc func editorFindUsages(_ sender: Any?) {
        guard let navigation = symbolNavigation else { return }
        let path = document.path
        let text = textView.string
        let offset = textView.selectedRange().location
        let anchor = caretScreenPoint()
        let window = textView.window
        Task { await navigation.findUsages(in: path, text: text, utf16Offset: offset, anchor: anchor, window: window) }
    }

    /// Переход к определению символа в позиции; `false` — навигации нет (нет индекса).
    @discardableResult
    func goToDeclaration(atUTF16Offset offset: Int, anchor: NSPoint?) -> Bool {
        guard let navigation = symbolNavigation else { return false }
        let path = document.path
        let text = textView.string
        let window = textView.window
        Task {
            await navigation.goToDeclaration(in: path, text: text, utf16Offset: offset, anchor: anchor, window: window)
        }
        return true
    }

    func installSymbolNavigation() {
        guard let view = textView as? EditorTextView else { return }
        view.commandClick = { [weak self] offset in
            self?.goToDeclaration(atUTF16Offset: offset, anchor: NSEvent.mouseLocation) ?? false
        }
        view.commandHover = { [weak self] offset in
            guard let self, let navigation = self.symbolNavigation else { return nil }
            return await navigation.navigableRange(in: self.document.path, text: self.textView.string, utf16Offset: offset)
        }
    }

    func validateSymbolItem(_ menuItem: NSMenuItem) -> Bool? {
        switch menuItem.action {
        case #selector(editorGoToDeclaration(_:)), #selector(editorFindUsages(_:)):
            symbolNavigation != nil
        default:
            nil
        }
    }
}
