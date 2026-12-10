// Палитры в духе JetBrains New UI (Dark / Light). Значения подобраны по открытой
// цветовой шкале New UI (Gray/Blue/Green/Red/Yellow) и схемам редактора Dark/Light;
// логотипы и иконки JetBrains не используются.

private func c(_ hex: StaticString) -> RGBAColor {
    // Литералы проверены тестами палитр; некорректный литерал — ошибка программиста.
    guard let color = RGBAColor(hex: "\(hex)") else { preconditionFailure("Bad color literal \(hex)") }
    return color
}

extension ThemePalette {
    public static let newUIDark = ThemePalette(appearance: .dark) { token in
        switch token {
        case .windowBackground: c("#2B2D30")
        case .panelBackground: c("#2B2D30")
        case .editorBackground: c("#1E1F22")
        case .separator: c("#1E1F22")
        case .hoverBackground: c("#393B40")

        case .textPrimary: c("#DFE1E5")
        case .textSecondary: c("#868A91")
        case .textDisabled: c("#6F737A")

        case .accent: c("#3574F0")
        case .accentForeground: c("#548AF7")
        case .focusRing: c("#3574F0")

        case .selectionBackground: c("#2E436E")
        case .selectionInactiveBackground: c("#393B40")

        case .editorCaret: c("#CED0D6")
        case .editorCurrentLine: c("#26282E")
        case .editorLineNumber: c("#4B5059")
        case .editorSelection: c("#214283")

        case .diffInsertedBackground: c("#253627")
        case .diffDeletedBackground: c("#402929")
        case .diffModifiedBackground: c("#25324D")
        case .diffInsertedGutter: c("#5FAD65")
        case .diffDeletedGutter: c("#DB5C5C")
        case .diffModifiedGutter: c("#548AF7")
        case .diffInlineInserted: c("#375239")
        case .diffInlineDeleted: c("#5E3838")

        case .fileStatusAdded: c("#73BD79")
        case .fileStatusModified: c("#70AEFF")
        case .fileStatusDeleted: c("#9DA0A8")
        case .fileStatusRenamed: c("#56A8F5")
        case .fileStatusUntracked: c("#D1675A")
        case .fileStatusIgnored: c("#848504")
        case .fileStatusConflicted: c("#DB5C5C")

        case .syntaxPlain: c("#BCBEC4")
        case .syntaxKeyword: c("#CF8E6D")
        case .syntaxString: c("#6AAB73")
        case .syntaxNumber: c("#2AACB8")
        case .syntaxComment: c("#7A7E85")
        case .syntaxType: c("#BCBEC4")
        case .syntaxFunction: c("#56A8F5")
        case .syntaxProperty: c("#C77DBB")
        case .syntaxConstant: c("#C77DBB")
        case .syntaxAttribute: c("#B3AE60")
        case .syntaxOperator: c("#BCBEC4")

        case .statusError: c("#DB5C5C")
        case .statusWarning: c("#D6AE58")
        case .statusSuccess: c("#5FAD65")
        case .statusInfo: c("#548AF7")
        }
    }

    public static let newUILight = ThemePalette(appearance: .light) { token in
        switch token {
        case .windowBackground: c("#F7F8FA")
        case .panelBackground: c("#F7F8FA")
        case .editorBackground: c("#FFFFFF")
        case .separator: c("#EBECF0")
        case .hoverBackground: c("#DFE1E5")

        case .textPrimary: c("#000000")
        case .textSecondary: c("#6C707E")
        case .textDisabled: c("#A8ADBD")

        case .accent: c("#3574F0")
        case .accentForeground: c("#315FBD")
        case .focusRing: c("#3574F0")

        case .selectionBackground: c("#D4E2FF")
        case .selectionInactiveBackground: c("#DFE1E5")

        case .editorCaret: c("#000000")
        case .editorCurrentLine: c("#F5F8FE")
        case .editorLineNumber: c("#AEB3C2")
        case .editorSelection: c("#A6D2FF")

        case .diffInsertedBackground: c("#DDF3E2")
        case .diffDeletedBackground: c("#FDE7E9")
        case .diffModifiedBackground: c("#E4ECFC")
        case .diffInsertedGutter: c("#369650")
        case .diffDeletedGutter: c("#DB3B4B")
        case .diffModifiedGutter: c("#4682FA")
        case .diffInlineInserted: c("#B7E4C2")
        case .diffInlineDeleted: c("#F7C6CB")

        case .fileStatusAdded: c("#1F7536")
        case .fileStatusModified: c("#315FBD")
        case .fileStatusDeleted: c("#6C707E")
        case .fileStatusRenamed: c("#2E55A3")
        case .fileStatusUntracked: c("#BC303E")
        case .fileStatusIgnored: c("#7F7F00")
        case .fileStatusConflicted: c("#CC3645")

        case .syntaxPlain: c("#080808")
        case .syntaxKeyword: c("#0033B3")
        case .syntaxString: c("#067D17")
        case .syntaxNumber: c("#1750EB")
        case .syntaxComment: c("#8C8C8C")
        case .syntaxType: c("#000000")
        case .syntaxFunction: c("#00627A")
        case .syntaxProperty: c("#871094")
        case .syntaxConstant: c("#871094")
        case .syntaxAttribute: c("#9E880D")
        case .syntaxOperator: c("#080808")

        case .statusError: c("#CC3645")
        case .statusWarning: c("#C27D04")
        case .statusSuccess: c("#208A3C")
        case .statusInfo: c("#3574F0")
        }
    }
}
