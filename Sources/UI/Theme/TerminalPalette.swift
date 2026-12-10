import SwiftTerm

// Цвета встроенного терминала: фон, текст, курсор и выделение — токены редактора темы,
// 16 цветов ANSI — консольные палитры в духе JetBrains New UI (Dark / Light).

private func c(_ hex: StaticString) -> RGBAColor {
    // Литералы проверены тестами палитр; некорректный литерал — ошибка программиста.
    guard let color = RGBAColor(hex: "\(hex)") else { preconditionFailure("Bad color literal \(hex)") }
    return color
}

/// Цвета терминала для одной схемы темы.
public struct TerminalPalette: Sendable, Equatable {
    public let background: RGBAColor
    public let foreground: RGBAColor
    public let caret: RGBAColor
    public let selection: RGBAColor
    /// Ровно 16 цветов ANSI: 0–7 обычные (black, red, green, yellow, blue, magenta, cyan, white),
    /// 8–15 — яркие. Остальные 256 цветов эмулятор выводит из них.
    public let ansi: [RGBAColor]

    public static func palette(for appearance: ThemeAppearance) -> TerminalPalette {
        let theme = ThemePalette.palette(for: appearance)
        return TerminalPalette(
            background: theme.color(for: .editorBackground),
            foreground: theme.color(for: .syntaxPlain),
            caret: theme.color(for: .editorCaret),
            selection: theme.color(for: .editorSelection),
            ansi: appearance == .dark ? darkANSI : lightANSI)
    }

    static let darkANSI: [RGBAColor] = [
        c("#000000"), c("#F0524F"), c("#5C962C"), c("#A68A0D"),
        c("#3993D4"), c("#A771BF"), c("#00A3A3"), c("#808080"),
        c("#595959"), c("#FF4050"), c("#4FC414"), c("#E5BF00"),
        c("#1FB0FF"), c("#ED7EED"), c("#00E5E5"), c("#FFFFFF"),
    ]

    static let lightANSI: [RGBAColor] = [
        c("#000000"), c("#C42E2B"), c("#2D7D16"), c("#8C6C00"),
        c("#1E5BC6"), c("#9C2FAE"), c("#00808A"), c("#9E9E9E"),
        c("#5C5C5C"), c("#E5413D"), c("#3C9A1B"), c("#B08A00"),
        c("#3B77E0"), c("#B444C7"), c("#0096A1"), c("#FFFFFF"),
    ]
}

extension TerminalPalette {
    /// Применить цвета к вью терминала SwiftTerm. Цвета статические: при смене схемы
    /// вызывающий применяет палитру новой схемы заново.
    @MainActor
    func apply(to view: TerminalView) {
        view.nativeBackgroundColor = background.nsColor
        view.nativeForegroundColor = foreground.nsColor
        view.caretColor = caret.nsColor
        view.selectedTextBackgroundColor = selection.nsColor
        view.installColors(ansi.map { SwiftTerm.Color(red8: UInt16($0.red), green8: UInt16($0.green), blue8: UInt16($0.blue)) })
    }
}
