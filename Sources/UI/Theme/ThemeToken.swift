/// Светлая или тёмная схема. Выбирает её система; приложение следует за ней.
/// Тема — деталь представления, поэтому живёт в UI, а не в Core.
public enum ThemeAppearance: String, CaseIterable, Sendable {
    case light
    case dark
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

}
