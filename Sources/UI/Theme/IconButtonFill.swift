import AppKit
import SwiftUI

// Заливка подсветки кнопок-значков. Это цвет поверх любого фона (панель, вкладка, полоса),
// поэтому он строится от системного `labelColor` с прозрачностью, а не от непрозрачного
// токена палитры; системные цвета допустимы только в этом каталоге.

extension NSColor {
    /// Динамическая заливка фона кнопки-значка в заданном состоянии.
    static func iconButtonFill(_ state: IconButtonState) -> NSColor {
        NSColor.labelColor.withAlphaComponent(state.fillOpacity)
    }
}

extension Color {
    static func iconButtonFill(_ state: IconButtonState) -> Color {
        Color(nsColor: .iconButtonFill(state))
    }
}
