/// Светлая или тёмная схема. Выбирает её система; приложение следует за ней.
public enum ThemeAppearance: String, CaseIterable, Sendable {
    case light
    case dark
}

/// Область интерфейса, к которой относится токен.
public enum ThemeTokenGroup: String, CaseIterable, Sendable {
    case surface, text, accent, selection, editor, diff, fileStatus, syntax, status
}

/// Семантический дизайн-токен цвета. Компоненты UI берут цвета только через токены,
/// а не литералами: палитра меняется в одном месте, тема переключается целиком.
public enum ThemeToken: String, CaseIterable, Sendable {
    // Поверхности.
    case windowBackground, panelBackground, editorBackground, separator, hoverBackground
    // Текст интерфейса.
    case textPrimary, textSecondary, textDisabled
    // Акцент: заливка основной кнопки, ссылки и акцентный текст, рамка фокуса.
    case accent, accentForeground, focusRing
    // Выделение в списках и деревьях.
    case selectionBackground, selectionInactiveBackground
    // Редактор.
    case editorCaret, editorCurrentLine, editorLineNumber, editorSelection
    // Diff: фон строк, метки на полях, внутристрочные изменения.
    case diffInsertedBackground, diffDeletedBackground, diffModifiedBackground
    case diffInsertedGutter, diffDeletedGutter, diffModifiedGutter
    case diffInlineInserted, diffInlineDeleted
    // Статусы файлов в Git.
    case fileStatusAdded, fileStatusModified, fileStatusDeleted, fileStatusRenamed
    case fileStatusUntracked, fileStatusIgnored, fileStatusConflicted
    // Подсветка синтаксиса.
    case syntaxPlain, syntaxKeyword, syntaxString, syntaxNumber, syntaxComment
    case syntaxType, syntaxFunction, syntaxProperty, syntaxConstant, syntaxAttribute, syntaxOperator
    // Статусы сообщений и уведомлений.
    case statusError, statusWarning, statusSuccess, statusInfo

    public var group: ThemeTokenGroup {
        switch self {
        case .windowBackground, .panelBackground, .editorBackground, .separator, .hoverBackground:
            .surface
        case .textPrimary, .textSecondary, .textDisabled:
            .text
        case .accent, .accentForeground, .focusRing:
            .accent
        case .selectionBackground, .selectionInactiveBackground:
            .selection
        case .editorCaret, .editorCurrentLine, .editorLineNumber, .editorSelection:
            .editor
        case .diffInsertedBackground, .diffDeletedBackground, .diffModifiedBackground,
             .diffInsertedGutter, .diffDeletedGutter, .diffModifiedGutter,
             .diffInlineInserted, .diffInlineDeleted:
            .diff
        case .fileStatusAdded, .fileStatusModified, .fileStatusDeleted, .fileStatusRenamed,
             .fileStatusUntracked, .fileStatusIgnored, .fileStatusConflicted:
            .fileStatus
        case .syntaxPlain, .syntaxKeyword, .syntaxString, .syntaxNumber, .syntaxComment,
             .syntaxType, .syntaxFunction, .syntaxProperty, .syntaxConstant, .syntaxAttribute, .syntaxOperator:
            .syntax
        case .statusError, .statusWarning, .statusSuccess, .statusInfo:
            .status
        }
    }
}
