/// Шрифт редактора, выбранный политикой: конкретное семейство или системный моноширинный
/// (на macOS это SF Mono).
public enum EditorFont: Equatable, Sendable {
    case family(String)
    case systemMonospaced
}

/// Правило выбора шрифта редактора: первое установленное семейство из списка,
/// иначе системный моноширинный. Наличие семейства проверяет вызывающий (замыкание), что делает правило тестируемым без установленных шрифтов.
public struct EditorFontPolicy: Equatable, Sendable {
    public let preferredFamilies: [String]
    public let size: Double

    public init(preferredFamilies: [String], size: Double) {
        self.preferredFamilies = preferredFamilies
        self.size = size
    }

    public static let `default` = EditorFontPolicy(preferredFamilies: ["JetBrains Mono"], size: 13)

    public func resolve(isFamilyAvailable: (String) -> Bool) -> EditorFont {
        preferredFamilies.first(where: isFamilyAvailable).map(EditorFont.family) ?? .systemMonospaced
    }
}
