import AppKit
import Core
import SwiftUI

// Единственное место UI, где палитра Core превращается в цвета и шрифты платформы.
// Остальные компоненты берут цвета через `NSColor.theme(_:)` / `Color.theme(_:)`;
// литералы цветов вне этого каталога ловит scripts/check-architecture.sh.

extension ThemeAppearance {
    /// Схема Core для внешнего вида AppKit: тёмная для Dark Aqua и её вариантов.
    public init(_ appearance: NSAppearance) {
        self = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? .dark : .light
    }
}

extension RGBAColor {
    /// Статический цвет sRGB, без привязки к теме.
    var nsColor: NSColor {
        NSColor(
            srgbRed: CGFloat(redComponent), green: CGFloat(greenComponent),
            blue: CGFloat(blueComponent), alpha: CGFloat(alphaComponent)
        )
    }
}

extension NSColor {
    /// Динамический цвет токена: AppKit резолвит его в момент отрисовки по текущему
    /// внешнему виду, поэтому смена системной темы применяется на лету без перезапуска.
    public static func theme(_ token: ThemeToken) -> NSColor {
        NSColor(name: NSColor.Name("MeatProxyIDE.\(token.rawValue)")) { appearance in
            ThemePalette.palette(for: ThemeAppearance(appearance)).color(for: token).nsColor
        }
    }
}

extension Color {
    /// Цвет токена для SwiftUI; динамический, как и `NSColor.theme(_:)`.
    public static func theme(_ token: ThemeToken) -> Color {
        Color(nsColor: .theme(token))
    }
}

extension NSFont {
    /// Шрифт редактора по политике Core: JetBrains Mono, если установлен, иначе SF Mono.
    @MainActor
    public static func editor(_ policy: EditorFontPolicy = .default) -> NSFont {
        let size = CGFloat(policy.size)
        let manager = NSFontManager.shared
        let resolved = policy.resolve { manager.availableMembers(ofFontFamily: $0)?.isEmpty == false }
        if case .family(let family) = resolved,
           let font = manager.font(withFamily: family, traits: [], weight: 5, size: size) {
            return font
        }
        return .monospacedSystemFont(ofSize: size, weight: .regular)
    }
}

/// Сообщает о смене светлой/тёмной схемы приложения — для потребителей, которые
/// кэшируют резолвленные цвета (CGColor слоёв, атрибуты текста). Обычным вью это
/// не нужно: динамические цвета перерисовываются сами.
@MainActor
public final class ThemeAppearanceObserver {
    public private(set) var appearance: ThemeAppearance
    private var observation: NSKeyValueObservation?

    public init(application: NSApplication = .shared, onChange: @escaping @MainActor (ThemeAppearance) -> Void) {
        appearance = ThemeAppearance(application.effectiveAppearance)
        observation = application.observe(\.effectiveAppearance, options: [.new]) { [weak self] app, _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let next = ThemeAppearance(app.effectiveAppearance)
                guard next != self.appearance else { return }
                self.appearance = next
                onChange(next)
            }
        }
    }

    deinit { observation?.invalidate() }
}
