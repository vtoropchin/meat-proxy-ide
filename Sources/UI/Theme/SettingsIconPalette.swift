import SwiftUI

/// Плашки иконок разделов окна Settings, как в System Settings: белый значок на цветной заливке,
/// одинаковой в обеих темах (цвет опознаёт раздел).
enum SettingsIconPalette {
    static let foreground = Color.white
    static let orange = Color(nsColor: RGBAColor(hex: "#F5793A")!.nsColor)
    static let gray = Color(nsColor: RGBAColor(hex: "#8E8E93")!.nsColor)
}
