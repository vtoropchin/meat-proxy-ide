import AppKit
import SwiftUI

/// Поля ввода приложения не рисуют системную рамку фокуса. Единственный механизм: SwiftUI —
/// `.noFocusRing()`, AppKit — `NSView.disableFocusRing()` (одно поле) и
/// `NSView.disableFocusRings()` (всё поддерево). Новые поля создавать только через них.
extension View {
    /// Убирает рамку фокуса у поля SwiftUI (`TextField`, `SecureField`, `TextEditor`).
    func noFocusRing() -> some View {
        focusEffectDisabled()
    }
}

extension NSView {
    /// Убирает рамку фокуса у одного вью и возвращает его.
    @discardableResult
    func disableFocusRing() -> Self {
        focusRingType = .none
        return self
    }

    /// Убирает рамку фокуса у вью и всех подвью. Не вызывать для вью с редактором кода.
    func disableFocusRings() {
        focusRingType = .none
        for subview in subviews { subview.disableFocusRings() }
    }

    /// Редактируемые `NSTextField`/`NSTextView` поддерева с включённой рамкой фокуса. Для тестов.
    func inputViewsWithFocusRing() -> [NSView] {
        var result: [NSView] = []
        let editable = (self as? NSTextField)?.isEditable ?? (self as? NSTextView)?.isEditable ?? false
        if editable && focusRingType != .none { result.append(self) }
        for subview in subviews { result += subview.inputViewsWithFocusRing() }
        return result
    }
}
