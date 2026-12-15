import AppKit
import Core

/// Подпись кандидата в меню выбора и в списках: «имя — контейнер · путь:строка».
enum SymbolRowText {
    static func title(_ item: SymbolOccurrence) -> String {
        let place = "\(item.path.rawValue):\(item.line)"
        let container = item.container.map { "\($0) · " } ?? ""
        return "\(item.name) — \(container)\(place)"
    }
}

/// Выбор определения из нескольких: нативное меню у курсора.
@MainActor
public enum SymbolChooser {
    private final class Target: NSObject {
        var picked: Int?
        @objc func pick(_ sender: NSMenuItem) { picked = sender.tag }
    }

    /// `point` — экранная точка; `nil` — положение мыши. `nil` в ответе — меню закрыто без выбора.
    public static func choose(_ items: [SymbolOccurrence], at point: NSPoint?) -> SymbolOccurrence? {
        let target = Target()
        let menu = NSMenu()
        menu.autoenablesItems = false
        for (offset, item) in items.enumerated() {
            let entry = NSMenuItem(title: SymbolRowText.title(item), action: #selector(Target.pick(_:)), keyEquivalent: "")
            entry.target = target
            entry.tag = offset
            menu.addItem(entry)
        }
        menu.popUp(positioning: nil, at: point ?? NSEvent.mouseLocation, in: nil)
        return target.picked.map { items[$0] }
    }
}
