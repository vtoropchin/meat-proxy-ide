import AppKit

/// Цвета аватаров проектов (номер — `Core.ProjectAvatar.colorIndex`). Одни и те же в обеих темах:
/// цвет опознаёт проект, белые буквы читаются на всех.
enum ProjectAvatarPalette {
    static let text = NSColor.white
    static let backgrounds: [NSColor] = [
        "#3D7DD8", "#2E9E8F", "#4E9A3A", "#B8860B", "#D0702B", "#C94F4F", "#B4508F", "#7A5CC9",
    ].map { RGBAColor(hex: $0)!.nsColor }
}
