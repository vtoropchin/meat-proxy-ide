/// Палитра одной схемы: значение каждого токена. Полнота гарантирована компилятором —
/// значения задаются исчерпывающим `switch` по `ThemeToken`.
public struct ThemePalette: Sendable {
    public let appearance: ThemeAppearance
    private let resolve: @Sendable (ThemeToken) -> RGBAColor

    public init(appearance: ThemeAppearance, resolve: @escaping @Sendable (ThemeToken) -> RGBAColor) {
        self.appearance = appearance
        self.resolve = resolve
    }

    public func color(for token: ThemeToken) -> RGBAColor { resolve(token) }

    /// Палитра в стиле New UI для схемы, выбранной системой.
    public static func palette(for appearance: ThemeAppearance) -> ThemePalette {
        switch appearance {
        case .dark: .newUIDark
        case .light: .newUILight
        }
    }
}
