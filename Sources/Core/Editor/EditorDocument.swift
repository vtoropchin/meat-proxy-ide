import Observation

/// Открытый файл — вкладка редактора.
///
/// Живой текст правки хранит текстовый компонент UI (буфер); модель держит снимок, загруженный
/// с диска, признак несохранённых правок и отметки на полях. Текст буфера модель получает
/// через `textSource`, который подключает UI: без копирования текста на каждое нажатие.
/// Состояние меняет только `EditorSession`.
@MainActor
@Observable
public final class EditorDocument: Identifiable {
    public nonisolated let path: RepoPath
    public nonisolated var id: RepoPath { path }

    /// Содержимое с диска: последний загруженный или сохранённый снимок.
    public internal(set) var content: EditorContent
    /// Растёт, когда снимок заменён (перезагрузка с диска): UI заменяет буфер.
    public internal(set) var contentVersion = 0
    public internal(set) var hasUnsavedChanges = false
    public internal(set) var isSaving = false
    /// Ошибка последнего сохранения; сбрасывается успешным.
    public internal(set) var saveError: EditorFileError?
    /// Файл удалён с диска вне редактора; буфер остаётся до закрытия или сохранения.
    public internal(set) var isDeletedOnDisk = false
    /// Отметки изменённых строк относительно HEAD; пусто, если базы нет (новый файл).
    public internal(set) var changeMarkers: [LineChangeMarker] = []
    /// Запрос перейти к позиции (открытие из дерева, Find in Files, ⌘L). UI выполняет его и
    /// сбрасывает через `EditorSession.didReveal`.
    public internal(set) var revealRequest: RevealRequest?

    /// Текст буфера. Подключает UI при показе вкладки; `nil` от источника или нет источника —
    /// загруженный снимок. Сознательный компромисс: модель берёт текст у UI по запросу
    /// (сохранение, отметки, подсветка), чтобы не копировать буфер на каждое нажатие.
    @ObservationIgnored public var textSource: (@MainActor () -> String?)?

    /// Текст HEAD для отметок на полях.
    @ObservationIgnored var baseline: String?
    @ObservationIgnored var markersGeneration = 0
    @ObservationIgnored var highlightGeneration = 0

    init(path: RepoPath, content: EditorContent) {
        self.path = path
        self.content = content
    }

    public var title: String { path.fileName }

    /// Текстовый файл, который можно править (не заглушка и не «только чтение»).
    public var isEditable: Bool {
        if case .text(_, _, let readOnly) = content { return !readOnly }
        return false
    }

    /// Текст из снимка; `nil` для заглушки.
    public var loadedText: String? {
        if case .text(let text, _, _) = content { return text }
        return nil
    }

    var encoding: TextEncoding? {
        if case .text(_, let encoding, _) = content { return encoding }
        return nil
    }

    /// Текущий текст: буфер, если подключён, иначе снимок.
    var currentText: String? {
        guard loadedText != nil else { return nil }
        return (textSource?() ?? nil) ?? loadedText
    }
}

/// Запрос перехода к позиции; новый `id` у каждого запроса, даже к той же позиции.
public struct RevealRequest: Equatable, Sendable {
    public var position: TextPosition
    public var id: Int

    public init(position: TextPosition, id: Int) {
        self.position = position
        self.id = id
    }
}
