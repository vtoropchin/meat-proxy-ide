/// Какую историю читает лог.
public enum LogBranchFilter: Equatable, Sendable {
    /// Все ветки, теги и remote-ветки.
    case all
    /// Текущий HEAD: ветка, на которой стоит рабочее дерево, или detached-коммит.
    case head
    /// Полное имя ссылки (`refs/heads/main`).
    case branch(String)
}

/// Фильтр лога: ветка задаёт, какую историю читать; автор и текст отбирают коммиты из
/// прочитанной истории без нового запуска git.
public struct LogFilter: Equatable, Sendable {
    public var branch: LogBranchFilter
    /// Подстрока имени или почты автора, без учёта регистра.
    public var author: String
    /// Подстрока заголовка, текста сообщения или начало хэша, без учёта регистра.
    public var text: String

    public init(branch: LogBranchFilter = .all, author: String = "", text: String = "") {
        self.branch = branch
        self.author = author
        self.text = text
    }

    /// Задан ли отбор по автору или тексту (граф для такой выборки не рисуется: в ней
    /// нет промежуточных коммитов).
    public var narrowsCommits: Bool {
        !Self.normalized(author).isEmpty || !Self.normalized(text).isEmpty
    }

    /// Вход в историю для `git log`.
    public var revisions: LogQuery.Revisions {
        switch branch {
        case .all: .all
        case .head: .head
        case .branch(let name): .revisions([name])
        }
    }

    /// Предикат отбора: нормализует строки фильтра один раз на весь список.
    public func predicate() -> @Sendable (Commit) -> Bool {
        let author = Self.normalized(author)
        let text = Self.normalized(text)
        return { commit in
            if !author.isEmpty,
                !commit.author.name.lowercased().contains(author),
                !commit.author.email.lowercased().contains(author)
            {
                return false
            }
            if !text.isEmpty,
                !commit.subject.lowercased().contains(text),
                !commit.body.lowercased().contains(text),
                !commit.id.hex.hasPrefix(text)
            {
                return false
            }
            return true
        }
    }

    private static func normalized(_ value: String) -> String {
        String(value.lowercased().drop(while: \.isWhitespace).reversed().drop(while: \.isWhitespace).reversed())
    }
}
