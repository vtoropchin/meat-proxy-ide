/// Текст сообщения коммита для лога: одна строка для таблицы и полный текст для подсказки.
public enum CommitMessage {
    /// Первая непустая строка сообщения без пробелов по краям; переводы строк `\n`, `\r\n`
    /// и `\r` — границы строк. Пустое сообщение — пустая строка.
    public static func firstLine(of message: String) -> String {
        for line in message.split(omittingEmptySubsequences: true, whereSeparator: \.isNewline) {
            let trimmed = line.drop(while: \.isWhitespace).reversed().drop(while: \.isWhitespace).reversed()
            if !trimmed.isEmpty { return String(trimmed) }
        }
        return ""
    }

    /// Полное сообщение: заголовок и тело через пустую строку (как его хранит git).
    public static func full(subject: String, body: String) -> String {
        body.isEmpty ? subject : subject + "\n\n" + body
    }
}

extension Commit {
    /// Одна строка для колонки Subject лога: первая физическая строка сообщения.
    public var summaryLine: String { CommitMessage.firstLine(of: subjectParagraph ?? subject) }

    /// Полное сообщение коммита с исходными переводами строк (первый абзац и тело).
    public var fullMessage: String { CommitMessage.full(subject: subjectParagraph ?? subject, body: body) }
}
