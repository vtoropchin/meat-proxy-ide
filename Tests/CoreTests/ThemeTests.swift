import Core
import Testing

@Suite struct RGBAColorTests {
    @Test func parsesSixDigitHex() {
        #expect(RGBAColor(hex: "#3574F0") == RGBAColor(red: 0x35, green: 0x74, blue: 0xF0))
        #expect(RGBAColor(hex: "1e1f22") == RGBAColor(red: 0x1E, green: 0x1F, blue: 0x22))
    }

    @Test func parsesEightDigitHexWithAlpha() {
        #expect(RGBAColor(hex: "#3574F080") == RGBAColor(red: 0x35, green: 0x74, blue: 0xF0, alpha: 0x80))
    }

    @Test func rejectsMalformedHex() {
        #expect(RGBAColor(hex: "#12345") == nil)
        #expect(RGBAColor(hex: "#GGGGGG") == nil)
        #expect(RGBAColor(hex: "") == nil)
        #expect(RGBAColor(hex: "#+12345") == nil)
    }

    @Test func formatsHex() {
        #expect(RGBAColor(red: 0x35, green: 0x74, blue: 0xF0).hex == "#3574F0")
        #expect(RGBAColor(red: 0x35, green: 0x74, blue: 0xF0, alpha: 0x80).hex == "#3574F080")
    }

    @Test func componentsAreUnitInterval() {
        let color = RGBAColor(red: 255, green: 0, blue: 51, alpha: 255)
        #expect(color.redComponent == 1)
        #expect(color.greenComponent == 0)
        #expect(color.blueComponent == 0.2)
        #expect(color.alphaComponent == 1)
    }

    @Test func contrastRatioFollowsWCAG() {
        let black = RGBAColor(red: 0, green: 0, blue: 0)
        let white = RGBAColor(red: 255, green: 255, blue: 255)
        #expect(abs(black.contrastRatio(with: white) - 21) < 0.001)
        #expect(abs(white.contrastRatio(with: white) - 1) < 0.001)
    }
}

@Suite struct ThemePaletteTests {
    @Test func appearanceSelectsMatchingPalette() {
        #expect(ThemePalette.palette(for: .dark).appearance == .dark)
        #expect(ThemePalette.palette(for: .light).appearance == .light)
    }

    @Test(arguments: ThemeAppearance.allCases)
    func everyTokenIsOpaque(appearance: ThemeAppearance) {
        let palette = ThemePalette.palette(for: appearance)
        for token in ThemeToken.allCases {
            let color = palette.color(for: token)
            #expect(color.alpha == 255, "\(token) is not opaque in \(appearance)")
        }
    }

    @Test func darkAndLightDifferForBackgrounds() {
        let dark = ThemePalette.palette(for: .dark)
        let light = ThemePalette.palette(for: .light)
        for token in [ThemeToken.windowBackground, .panelBackground, .editorBackground, .textPrimary] {
            #expect(dark.color(for: token) != light.color(for: token), "\(token) is the same in both themes")
        }
    }

    @Test(arguments: ThemeAppearance.allCases)
    func darkPaletteIsDarkAndLightIsLight(appearance: ThemeAppearance) {
        let palette = ThemePalette.palette(for: appearance)
        let background = palette.color(for: .editorBackground).relativeLuminance
        switch appearance {
        case .dark: #expect(background < 0.1)
        case .light: #expect(background > 0.8)
        }
    }

    /// Текст и подсветка синтаксиса читаются на фоне редактора и панелей (WCAG AA для крупного текста ≥ 3).
    @Test(arguments: ThemeAppearance.allCases)
    func foregroundTokensAreReadable(appearance: ThemeAppearance) {
        let palette = ThemePalette.palette(for: appearance)
        let foregrounds: [ThemeToken] = [.textPrimary, .textSecondary, .accentForeground]
            + ThemeToken.allCases.filter { $0.group == .syntax || $0.group == .fileStatus }
        for background in [ThemeToken.editorBackground, .panelBackground] {
            for token in foregrounds where token != .syntaxComment {
                let ratio = palette.color(for: token).contrastRatio(with: palette.color(for: background))
                #expect(ratio >= 3, "\(token) on \(background) in \(appearance): \(ratio)")
            }
        }
        #expect(palette.color(for: .textPrimary).contrastRatio(with: palette.color(for: .editorBackground)) >= 7)
    }

    @Test func tokensAreGroupedForEveryArea() {
        let groups = Set(ThemeToken.allCases.map(\.group))
        #expect(groups == Set(ThemeTokenGroup.allCases))
    }
}

@Suite struct EditorFontPolicyTests {
    @Test func prefersJetBrainsMonoWhenInstalled() {
        let policy = EditorFontPolicy.default
        #expect(policy.resolve { $0 == "JetBrains Mono" } == .family("JetBrains Mono"))
    }

    @Test func fallsBackToSystemMonospacedFont() {
        #expect(EditorFontPolicy.default.resolve { _ in false } == .systemMonospaced)
    }

    @Test func honoursPreferenceOrder() {
        let policy = EditorFontPolicy(preferredFamilies: ["A", "B"], size: 13)
        #expect(policy.resolve { $0 == "B" } == .family("B"))
        #expect(policy.resolve { _ in true } == .family("A"))
    }

    @Test func defaultSizeIsReadable() {
        #expect(EditorFontPolicy.default.size == 13)
    }
}
