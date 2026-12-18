/// Что с чем сравнивать.
public enum DiffTarget: Equatable, Sendable {
    /// Индекс → рабочее дерево (неиндексированные изменения).
    case workingTree
    /// HEAD → индекс (то, что войдёт в коммит).
    case staged
    /// HEAD → рабочее дерево (все изменения).
    case workingTreeAgainstHead
    /// Пусто → файл: неотслеживаемый файл как новый.
    case untracked(RepoPath)
    /// Коммит относительно первого родителя (для деталей коммита в логе).
    case commit(ObjectID)
    /// Изменения `head` относительно общей базы с `base` (`git diff base...head`, как в PR/MR).
    case range(base: ObjectID, head: ObjectID)
    /// Изменения нескольких коммитов лога: от первого родителя `oldest` (у корневого — пустое
    /// дерево) до `newest` (`git diff oldest^ newest`).
    case commitSpan(oldest: ObjectID, newest: ObjectID)
}

/// Изменения одного файла.
public struct FileDiff: Equatable, Sendable {
    public enum Change: Equatable, Sendable {
        case modified
        case added
        case deleted
        case renamed
        case copied
    }

    /// Путь до изменения; `nil` у нового файла.
    public var oldPath: RepoPath?
    /// Путь после изменения; `nil` у удалённого файла.
    public var newPath: RepoPath?
    public var change: Change
    public var oldMode: String?
    public var newMode: String?
    public var isBinary: Bool
    public var hunks: [DiffHunk]

    public init(
        oldPath: RepoPath?, newPath: RepoPath?, change: Change, oldMode: String? = nil,
        newMode: String? = nil, isBinary: Bool = false, hunks: [DiffHunk] = []
    ) {
        self.oldPath = oldPath
        self.newPath = newPath
        self.change = change
        self.oldMode = oldMode
        self.newMode = newMode
        self.isBinary = isBinary
        self.hunks = hunks
    }

    /// Путь для показа: новый, а у удалённого — старый.
    public var path: RepoPath { newPath ?? oldPath ?? "" }
}

/// Чанк диффа (`@@ -a,b +c,d @@`).
public struct DiffHunk: Equatable, Sendable {
    public var oldStart: Int
    public var oldCount: Int
    public var newStart: Int
    public var newCount: Int
    /// Текст после второго `@@` (обычно сигнатура функции).
    public var section: String
    public var lines: [DiffLine]

    public init(
        oldStart: Int, oldCount: Int, newStart: Int, newCount: Int, section: String = "",
        lines: [DiffLine]
    ) {
        self.oldStart = oldStart
        self.oldCount = oldCount
        self.newStart = newStart
        self.newCount = newCount
        self.section = section
        self.lines = lines
    }
}

/// Строка чанка. Содержимое хранится байтами, чтобы частичный коммит не исказил
/// файлы не в UTF-8; `text` — для показа.
public struct DiffLine: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case context
        case added
        case removed
    }

    public var kind: Kind
    /// Байты строки без префикса и без завершающего `\n`.
    public var bytes: [UInt8]
    /// Строка последняя в файле и не завершена переводом строки (`\ No newline at end of file`).
    public var missingNewline: Bool
    /// Номер строки в старой версии (у контекста и удалённых).
    public var oldLine: Int?
    /// Номер строки в новой версии (у контекста и добавленных).
    public var newLine: Int?

    public init(
        kind: Kind, bytes: [UInt8], missingNewline: Bool = false, oldLine: Int? = nil,
        newLine: Int? = nil
    ) {
        self.kind = kind
        self.bytes = bytes
        self.missingNewline = missingNewline
        self.oldLine = oldLine
        self.newLine = newLine
    }

    public init(_ kind: Kind, _ text: String, missingNewline: Bool = false) {
        self.init(kind: kind, bytes: Array(text.utf8), missingNewline: missingNewline)
    }

    public var text: String { String(decoding: bytes, as: UTF8.self) }
}
