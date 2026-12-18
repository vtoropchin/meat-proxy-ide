import SwiftUI

/// Плашки иконок разделов окна Settings, как в System Settings: белый значок на цветной заливке,
/// одинаковой в обеих темах (цвет опознаёт раздел).
enum SettingsIconPalette {
    static let foreground = Color.white
    static let gray = Color(nsColor: RGBAColor(hex: "#8E8E93")!.nsColor)
}
