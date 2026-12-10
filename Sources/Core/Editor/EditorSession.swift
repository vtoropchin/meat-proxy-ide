import Observation

/// Ответ пользователя о несохранённых правках при закрытии вкладки или окна.
public enum UnsavedChoice: Sendable {
    case save, discard, cancel
}

/// Ошибка открытия файла (вкладка не создана).
public struct EditorOpenFailure: Equatable, Sendable {
    public var path: RepoPath
    public var error: EditorFileError

    public init(path: RepoPath, error: EditorFileError) {
        self.path = path
        self.error = error
    }
}

/// Вкладки редактора окна проекта: открытие, выбор, закрытие, сохранение и сверка с HEAD.
///
/// Панели (дерево проекта, Find in Files, коммит) открывают файлы через `open(_:at:)`.
@MainActor
@Observable
public final class EditorSession {
    /// Вкладки в порядке показа.
    public private(set) var documents: [EditorDocument] = []
    public private(set) var selectedPath: RepoPath?
    /// Последняя ошибка открытия; сбрасывается успешным открытием или `dismissOpenFailure`.
    public private(set) var openFailure: EditorOpenFailure?

    /// Подсветка синтаксиса; `nil` — без подсветки.
    @ObservationIgnored public let highlighter: (any SyntaxHighlighting)?
    /// Сверка открытых файлов с диском; подключается в Main.
    @ObservationIgnored public var observer: (any OpenDocumentsObserver)?

    @ObservationIgnored private let files: any TextFileAccess
    @ObservationIgnored private let baseline: (any DiffReading)?
    @ObservationIgnored private let policy: TextDecodingPolicy
    @ObservationIgnored private var opening: [RepoPath: Task<Void, Never>] = [:]
    @ObservationIgnored private var revealCounter = 0

    /// - Parameters:
    ///   - files: чтение и запись файлов рабочего дерева.
    ///   - baseline: источник версии HEAD для отметок на полях; `nil` — без отметок.
    ///   - observer: сверка открытых файлов с диском (задача FSEvents); можно задать и позже.
    public init(
        files: any TextFileAccess, baseline: (any DiffReading)?, highlighter: (any SyntaxHighlighting)? = nil,
        observer: (any OpenDocumentsObserver)? = nil, policy: TextDecodingPolicy = .default
    ) {
        self.files = files
        self.baseline = baseline
        self.highlighter = highlighter
        self.observer = observer
        self.policy = policy
    }

    public var selected: EditorDocument? {
        selectedPath.flatMap(document(for:))
    }

    public func document(for path: RepoPath) -> EditorDocument? {
        documents.first { $0.path == path }
    }

    public var hasUnsavedChanges: Bool {
        documents.contains { $0.hasUnsavedChanges }
    }

    public var unsavedDocuments: [EditorDocument] {
        documents.filter(\.hasUnsavedChanges)
    }

    // MARK: - Вкладки

    /// Открыть файл во вкладке (уже открытый — выбрать) и, если задана позиция, перейти к ней.
    /// Ошибка чтения — `openFailure`, вкладка не создаётся.
    public func open(_ path: RepoPath, at position: TextPosition? = nil) async {
        if let running = opening[path] {
            await running.value
        } else if document(for: path) == nil {
            let task = Task { await self.load(path) }
            opening[path] = task
            await task.value
            opening[path] = nil
        }
        guard let document = document(for: path) else { return }
        selectedPath = path
        if let position { requestReveal(position, in: document) }
    }

    public func select(_ path: RepoPath) {
        guard document(for: path) != nil else { return }
        selectedPath = path
    }

    /// Закрыть вкладку без вопросов: несохранённые правки теряются (спрашивает UI).
    public func close(_ path: RepoPath) {
        guard let index = documents.firstIndex(where: { $0.path == path }) else { return }
        documents.remove(at: index)
        if selectedPath == path {
            // Как в JetBrains: соседняя вкладка справа, иначе слева.
            selectedPath = documents.isEmpty ? nil : documents[min(index, documents.count - 1)].path
        }
        observer?.editorDidClose(path)
    }

    /// Закрыть вкладку по ответу на вопрос о несохранённых правках (вкладку без правок —
    /// сразу). `save` закрывает, только если запись удалась. `true` — вкладка закрыта.
    @discardableResult
    public func close(_ path: RepoPath, resolving choice: UnsavedChoice) async -> Bool {
        guard let document = document(for: path) else { return true }
        if document.hasUnsavedChanges {
            switch choice {
            case .cancel: return false
            // Правки, набранные во время записи, не теряются: вкладка остаётся открытой.
            case .save: guard await save(path), !document.hasUnsavedChanges else { return false }
            case .discard: break
            }
        }
        close(path)
        return true
    }

    /// Можно ли закрыть окно по ответу о несохранённых правках всех вкладок: `save` — только
    /// если всё записалось. Вкладки не закрываются: окно закрывается целиком.
    public func resolveUnsavedForClosing(_ choice: UnsavedChoice) async -> Bool {
        guard hasUnsavedChanges else { return true }
        switch choice {
        case .cancel: return false
        case .discard: return true
        case .save: return await saveAll() && !hasUnsavedChanges
        }
    }

    public func dismissOpenFailure() {
        openFailure = nil
    }

    /// Перейти к позиции в открытом файле (⌘L).
    public func reveal(_ position: TextPosition, in path: RepoPath) {
        guard let document = document(for: path) else { return }
        requestReveal(position, in: document)
    }

    /// UI выполнил запрос перехода.
    public func didReveal(_ request: RevealRequest, in path: RepoPath) {
        guard let document = document(for: path), document.revealRequest == request else { return }
        document.revealRequest = nil
    }

    // MARK: - Правка и сохранение

    /// Буфер изменён пользователем.
    public func markEdited(_ path: RepoPath) {
        guard let document = document(for: path), document.isEditable, !document.hasUnsavedChanges else { return }
        document.hasUnsavedChanges = true
        observer?.editorDidChangeUnsavedState(path, hasUnsavedChanges: true)
    }

    /// Сохранить текст буфера (`textSource`) на диск. `false` — ошибка в `saveError`
    /// либо сохранять нечего (заглушка, только чтение).
    @discardableResult
    public func save(_ path: RepoPath) async -> Bool {
        guard let document = document(for: path), document.isEditable, !document.isSaving,
            let encoding = document.encoding, let text = document.currentText
        else { return false }
        let bytes = encoding.encode(text)
        document.isSaving = true
        defer { document.isSaving = false }
        do {
            try await files.write(bytes, to: path)
        } catch {
            document.saveError = error
            return false
        }
        document.saveError = nil
        document.isDeletedOnDisk = false
        document.content = .text(text, encoding: encoding, readOnly: false)
        // Наблюдатель узнаёт о записи первым: монитор сбрасывает у себя флаг правок.
        observer?.editorDidSave(path, content: bytes)
        // Правки, сделанные во время записи, остаются несохранёнными — и у наблюдателя тоже.
        let unchangedSinceSnapshot = document.currentText == text
        if unchangedSinceSnapshot {
            if document.hasUnsavedChanges {
                document.hasUnsavedChanges = false
                observer?.editorDidChangeUnsavedState(path, hasUnsavedChanges: false)
            }
        } else if document.hasUnsavedChanges {
            observer?.editorDidChangeUnsavedState(path, hasUnsavedChanges: true)
        }
        return true
    }

    /// Сохранить все вкладки с правками. `false` — хотя бы одна не сохранилась.
    @discardableResult
    public func saveAll() async -> Bool {
        var succeeded = true
        for document in documents where document.hasUnsavedChanges {
            if await !save(document.path) { succeeded = false }
        }
        return succeeded
    }

    // MARK: - Подсветка

    /// Раскраска текущего текста вкладки; `nil` — подсветки нет, вкладка закрыта, заглушка или
    /// пришёл более поздний запрос (устаревший результат не нужен).
    public func highlights(for path: RepoPath) async -> [SyntaxSpan]? {
        guard let highlighter, let document = document(for: path), let text = document.currentText else { return nil }
        document.highlightGeneration += 1
        let generation = document.highlightGeneration
        let spans = await Task.detached(priority: .utility) { await highlighter.highlight(text, path: path) }.value
        guard document.highlightGeneration == generation, self.document(for: path) === document else { return nil }
        return spans
    }

    // MARK: - Отметки на полях

    /// Пересчитать отметки по текущему тексту буфера (после правок, с задержкой в UI).
    public func updateChangeMarkers(_ path: RepoPath) async {
        guard let document = document(for: path) else { return }
        document.markersGeneration += 1
        let generation = document.markersGeneration
        guard let base = document.baseline, let text = document.currentText else {
            document.changeMarkers = []
            return
        }
        let markers = await Task.detached(priority: .userInitiated) {
            LineChangeMarkers.compute(base: base, current: text)
        }.value
        // Устаревший результат (пришёл более поздний пересчёт или вкладка закрыта) не применяется.
        guard document.markersGeneration == generation, self.document(for: path) === document else { return }
        if document.changeMarkers != markers { document.changeMarkers = markers }
    }

    /// Перечитать HEAD всех вкладок (после коммита, checkout) и пересчитать отметки.
    public func refreshBaselines() async {
        for document in documents {
            document.baseline = await loadBaseline(document.path)
            await updateChangeMarkers(document.path)
        }
    }

    // MARK: - Внешние изменения (FSEvents)

    /// Заменить содержимое вкладки версией с диска; несохранённые правки отбрасываются.
    public func reloadFromDisk(_ path: RepoPath, content bytes: [UInt8]) async {
        guard let document = document(for: path) else { return }
        document.content = policy.decode(bytes)
        document.contentVersion += 1
        document.isDeletedOnDisk = false
        document.saveError = nil
        if document.hasUnsavedChanges {
            document.hasUnsavedChanges = false
            observer?.editorDidChangeUnsavedState(path, hasUnsavedChanges: false)
        }
        await updateChangeMarkers(path)
    }

    /// Файл удалён с диска: вкладка без правок закрывается, с правками — остаётся с пометкой.
    public func fileDeletedOnDisk(_ path: RepoPath) {
        guard let document = document(for: path) else { return }
        if document.hasUnsavedChanges {
            document.isDeletedOnDisk = true
        } else {
            close(path)
        }
    }

    // MARK: - Внутреннее

    private func load(_ path: RepoPath) async {
        async let headText = loadBaseline(path)
        let result: FileReadResult
        do {
            result = try await files.read(path, maxBytes: policy.maxBytes)
        } catch {
            openFailure = EditorOpenFailure(path: path, error: error)
            _ = await headText
            return
        }
        let document = EditorDocument(path: path, content: policy.decode(result))
        document.baseline = await headText
        openFailure = nil
        documents.append(document)
        // Слишком большой файл (заглушка) наблюдателю не сообщается: сверка читала бы его
        // целиком при каждом событии.
        if case .content(let bytes) = result {
            observer?.editorDidOpen(path, diskContent: bytes)
        }
        await updateChangeMarkers(path)
    }

    private func loadBaseline(_ path: RepoPath) async -> String? {
        guard let baseline else { return nil }
        // Нет в HEAD (новый файл), нет HEAD, бинарный — без отметок.
        guard let bytes = try? await baseline.content(of: path, at: .head),
            case .text(let text, _, _) = policy.decode(bytes)
        else { return nil }
        return text
    }

    private func requestReveal(_ position: TextPosition, in document: EditorDocument) {
        revealCounter += 1
        document.revealRequest = RevealRequest(position: position, id: revealCounter)
    }
}
