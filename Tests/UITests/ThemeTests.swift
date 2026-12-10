import AppKit
import Core
import Testing
import UI

@MainActor
@Suite struct ThemeUITests {
    private func resolved(_ color: NSColor, in name: NSAppearance.Name) -> RGBAColor {
        var result = RGBAColor(red: 0, green: 0, blue: 0, alpha: 0)
        NSAppearance(named: name)!.performAsCurrentDrawingAppearance {
            let rgb = color.usingColorSpace(.sRGB)!
            result = RGBAColor(
                red: UInt8((rgb.redComponent * 255).rounded()),
                green: UInt8((rgb.greenComponent * 255).rounded()),
                blue: UInt8((rgb.blueComponent * 255).rounded()),
                alpha: UInt8((rgb.alphaComponent * 255).rounded())
            )
        }
        return result
    }

    @Test func mapsAppKitAppearancesToThemeAppearance() {
        #expect(ThemeAppearance(NSAppearance(named: .aqua)!) == .light)
        #expect(ThemeAppearance(NSAppearance(named: .darkAqua)!) == .dark)
        #expect(ThemeAppearance(NSAppearance(named: .vibrantDark)!) == .dark)
        #expect(ThemeAppearance(NSAppearance(named: .vibrantLight)!) == .light)
    }

    /// Один и тот же объект цвета даёт палитру той схемы, в которой рисуется:
    /// это и есть переключение темы на лету.
    @Test(arguments: ThemeToken.allCases)
    func dynamicColorFollowsAppearance(token: ThemeToken) {
        let color = NSColor.theme(token)
        #expect(resolved(color, in: .darkAqua) == ThemePalette.newUIDark.color(for: token))
        #expect(resolved(color, in: .aqua) == ThemePalette.newUILight.color(for: token))
    }

    @Test func editorFontIsMonospaced() {
        let font = NSFont.editor()
        #expect(font.isFixedPitch)
        #expect(font.pointSize == 13)
    }

    @Test func editorFontFallsBackToSystemMonospaced() {
        let font = NSFont.editor(EditorFontPolicy(preferredFamilies: ["No Such Font Family 42"], size: 11))
        #expect(font == NSFont.monospacedSystemFont(ofSize: 11, weight: .regular))
    }

    @Test func observerReportsAppearanceChanges() {
        let app = NSApplication.shared
        let original = app.appearance
        defer { app.appearance = original }

        app.appearance = NSAppearance(named: .aqua)
        var seen: [ThemeAppearance] = []
        let observer = ThemeAppearanceObserver(application: app) { seen.append($0) }
        #expect(observer.appearance == .light)

        app.appearance = NSAppearance(named: .darkAqua)
        app.appearance = NSAppearance(named: .darkAqua)
        app.appearance = NSAppearance(named: .aqua)
        #expect(seen == [.dark, .light])
        #expect(observer.appearance == .light)
    }
}
