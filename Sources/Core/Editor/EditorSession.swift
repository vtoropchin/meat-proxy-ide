import Foundation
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
/// Панели (дерево проекта, Find in Files, коммит) открывают файлы через `open(_:at:)`;
/// лог и панель Pull Requests — дифф файла коммита или PR/MR в preview-вкладке через `showCommitDiff`.
@MainActor
@Observable
public final class EditorSession {
    /// Вкладки файлов в порядке показа.
    public private(set) var documents: [EditorDocument] = []
    /// Preview-вкладка диффа файла коммита или PR/MR; показывается после вкладок файлов.
    public private(set) var commitDiff: CommitDiffTab?
    /// Выбранная вкладка: файл или дифф коммита.
    public private(set) var selectedTab: EditorTab?
    /// Последняя ошибка открытия; сбрасывается успешным открытием или `dismissOpenFailure`.
    public private(set) var openFailure: EditorOpenFailure?

    /// Подсветка синтаксиса; `nil` — без подсветки.
    @ObservationIgnored public let highlighter: (any SyntaxHighlighting)?
    /// Сверка открытых файлов с диском; подключается в Main.
    @ObservationIgnored public var observer: (any OpenDocumentsObserver)?
    /// Автосохранение (подключает окно проекта): правки буфера перезапускают отсчёт паузы.
    @ObservationIgnored public var autosave: EditorAutosave?

    @ObservationIgnored private let files: any TextFileAccess
    @ObservationIgnored private let baseline: (any DiffReading)?
    @ObservationIgnored private let policy: TextDecodingPolicy
    @ObservationIgnored private var opening: [RepoPath: Task<Void, Never>] = [:]
    @ObservationIgnored private var revealCounter = 0
    /// Ждущие конца идущей записи вкладки (`saveIfModified`).
    @ObservationIgnored private var saveWaiters: [RepoPath: [CheckedContinuation<Void, Never>]] = [:]
    /// Пути (файлы и каталоги), которые сейчас перемещаются или удаляются (`beginRelocation`).
    @ObservationIgnored private var relocating: Set<RepoPath> = []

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

    /// Выбранный файл; `nil`, если выбрана вкладка диффа коммита или вкладок нет.
    public var selectedPath: RepoPath? {
        if case .file(let path) = selectedTab { return path }
        return nil
    }

    /// Путь файла выбранной вкладки — и файловой, и диффа коммита; `nil` — вкладок нет.
    /// Так Select Opened File находит строку дерева.
    public var selectedFilePath: RepoPath? {
        switch selectedTab {
        case .file(let path): path
        case .commitDiff: commitDiff?.path
        case nil: nil
        }
    }

    public var selected: EditorDocument? {
        selectedPath.flatMap(document(for:))
    }

    /// Все вкладки в порядке показа: файлы, затем дифф коммита.
    public var tabs: [EditorTab] {
        documents.map { .file($0.path) } + (commitDiff == nil ? [] : [.commitDiff])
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
        selectedTab = .file(path)
        if let position { requestReveal(position, in: document) }
    }

    /// Файл можно открыть: он есть на диске и читается. `maxBytes: 0` — порт не обязан читать
    /// содержимое, если файл больше предела (адаптер диска отвечает `.tooLarge`).
    public func canOpen(_ path: RepoPath) async -> Bool {
        if document(for: path) != nil { return true }
        do {
            _ = try await files.read(path, maxBytes: 0)
            return true
        } catch {
            return error.kind != .notFound && error.kind != .isDirectory
        }
    }

    public func select(_ path: RepoPath) {
        guard document(for: path) != nil else { return }
        selectedTab = .file(path)
    }

    /// Закрыть вкладку без вопросов: несохранённые правки теряются (спрашивает UI).
    public func close(_ path: RepoPath) {
        guard let index = documents.firstIndex(where: { $0.path == path }) else { return }
        removeTab(.file(path)) { documents.remove(at: index) }
        observer?.editorDidClose(path)
    }

    // MARK: - Дифф файла коммита или PR/MR

    /// Показать дифф файла коммита или PR/MR в preview-вкладке и выбрать её. Вкладка одна: другой
    /// файл или коммит заменяет её содержимое, тот же — только выбирает её; закрытая
    /// вкладка создаётся снова.
    public func showCommitDiff(_ commit: ObjectID, _ path: RepoPath) {
        showCommitDiff(CommitDiffTab(commit: commit, path: path))
    }

    /// То же для готовой вкладки (в том числе дифф нескольких коммитов и PR/MR).
    public func showCommitDiff(_ tab: CommitDiffTab) {
        if commitDiff != tab { commitDiff = tab }
        selectedTab = .commitDiff
    }

    /// Выбрать вкладку (щелчок по полосе вкладок).
    public func select(_ tab: EditorTab) {
        switch tab {
        case .file(let path): select(path)
        case .commitDiff: if commitDiff != nil { selectedTab = .commitDiff }
        }
    }

    /// Закрыть preview-вкладку диффа коммита.
    public func closeCommitDiff() {
        guard commitDiff != nil else { return }
        removeTab(.commitDiff) { commitDiff = nil }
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
        guard let document = document(for: path), document.isEditable else { return }
        autosave?.bufferEdited()
        guard !document.hasUnsavedChanges else { return }
        document.hasUnsavedChanges = true
        observer?.editorDidChangeUnsavedState(path, hasUnsavedChanges: true)
    }

    /// Сохранить текст буфера (`textSource`) на диск. `false` — ошибка в `saveError`
    /// либо сохранять нечего (заглушка, только чтение).
    @discardableResult
    public func save(_ path: RepoPath) async -> Bool {
        guard let document = document(for: path), document.isEditable, !document.isSaving,
            !isRelocating(path),
            let encoding = document.encoding, let text = document.currentText
        else { return false }
        let bytes = encoding.encode(text)
        document.isSaving = true
        defer {
            document.isSaving = false
            saveWaiters.removeValue(forKey: path)?.forEach { $0.resume() }
        }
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

    /// Записать правки вкладки, если они есть; идущую запись (автосохранение) дождаться.
    /// Записывается текст буфера на момент вызова `save` (набранное во время записи остаётся
    /// несохранённым). `isBlocked` проверяется после ожидания: путь нельзя записывать без
    /// решения пользователя. `false` — запись не удалась или запрещена.
    public func saveIfModified(
        _ path: RepoPath, isBlocked: @MainActor (RepoPath) -> Bool
    ) async -> Bool {
        while let document = document(for: path), document.isSaving {
            await withCheckedContinuation { saveWaiters[path, default: []].append($0) }
        }
        guard let document = document(for: path), document.hasUnsavedChanges else { return true }
        guard !isBlocked(path) else { return false }
        return await save(path)
    }

    /// Сохранить все вкладки с правками. `false` — хотя бы одна не сохранилась.
    @discardableResult
    public func saveAll() async -> Bool {
        await saveAllFailures().isEmpty
    }

    /// Сохранить все вкладки с правками; результат — пути, которые сохранить не удалось
    /// (причина — в `saveError` вкладки), пусто — всё записано.
    public func saveAllFailures() async -> [RepoPath] {
        var failed: [RepoPath] = []
        for document in documents where document.hasUnsavedChanges {
            if await !save(document.path) { failed.append(document.path) }
        }
        return failed
    }

    // MARK: - Ресурсы документа

    /// Байты файла репозитория рядом с документом (картинки предпросмотра Markdown);
    /// `nil` — не читается или больше `maxBytes`.
    public func fileBytes(_ path: RepoPath, maxBytes: Int) async -> [UInt8]? {
        guard case .content(let bytes) = try? await files.readResource(path, maxBytes: maxBytes) else { return nil }
        return bytes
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
        guard let document = document(for: path), !isRelocating(path) else { return }
        if document.hasUnsavedChanges {
            document.isDeletedOnDisk = true
        } else {
            close(path)
        }
    }

    // MARK: - Перемещение и удаление файлов (дерево проекта)

    /// `path` — сам `ancestor` или лежит внутри него.
    public nonisolated static func path(_ path: RepoPath, isAtOrInside ancestor: RepoPath) -> Bool {
        path == ancestor || path.rawValue.hasPrefix(ancestor.rawValue + "/")
    }

    /// Файл или каталог `path` сейчас переместят или удалят: до `endRelocation` вкладки под ним
    /// не записываются (запись воссоздала бы старый путь) и не закрываются по событию удаления
    /// с диска. Идущие записи этих вкладок дожидаются.
    func beginRelocation(of path: RepoPath) async {
        relocating.insert(path)
        while let saving = documents.first(where: { $0.isSaving && Self.path($0.path, isAtOrInside: path) }) {
            let target = saving.path
            await withCheckedContinuation { saveWaiters[target, default: []].append($0) }
        }
    }

    func endRelocation(of path: RepoPath) {
        relocating.remove(path)
    }

    private func isRelocating(_ path: RepoPath) -> Bool {
        relocating.contains { Self.path(path, isAtOrInside: $0) }
    }

    /// Почему вкладки не дают переместить `source` в `destination`; `nil` — можно. Вкладка
    /// удалённого извне файла после переноса записалась бы на диск без решения пользователя, а
    /// две вкладки одного пути записали бы чужой текст.
    func relocationError(from source: RepoPath, to destination: RepoPath) -> String? {
        for document in documents {
            if Self.path(document.path, isAtOrInside: source) {
                if document.isDeletedOnDisk {
                    return String(localized: "“\(document.path.rawValue)” was deleted on disk and has unsaved changes. Save or close its tab first", table: "Core", comment: "Move blocked by an open tab; %@ is the path")
                }
            } else if Self.path(document.path, isAtOrInside: destination) {
                return String(localized: "“\(document.path.rawValue)” is open in a tab. Close the tab first", table: "Core", comment: "Move blocked by an open tab; %@ is the path")
            }
        }
        return nil
    }

    /// Файл или каталог перемещён на диске: вкладки под `source` переходят на пути под
    /// `destination` вместе с несохранёнными правками, порядком и выбором.
    public func relocateTabs(from source: RepoPath, to destination: RepoPath) {
        for index in documents.indices {
            let old = documents[index]
            guard Self.path(old.path, isAtOrInside: source) else { continue }
            let moved = RepoPath(destination.rawValue + old.path.rawValue.dropFirst(source.rawValue.count))
            var content = old.content
            // Текст буфера становится снимком: панель новой вкладки строится из него.
            if case .text(_, let encoding, let readOnly) = content, let text = old.currentText {
                content = .text(text, encoding: encoding, readOnly: readOnly)
            }
            let document = EditorDocument(path: moved, content: content)
            document.hasUnsavedChanges = old.hasUnsavedChanges
            document.baseline = old.baseline
            document.changeMarkers = old.changeMarkers
            documents[index] = document
            if selectedTab == .file(old.path) { selectedTab = .file(moved) }
            observer?.editorDidMove(from: old.path, to: moved)
        }
    }

    /// Файл или каталог удалён пользователем: вкладки под `path` закрываются, правки отбрасываются.
    func closeTabs(atOrInside path: RepoPath) {
        for document in documents where Self.path(document.path, isAtOrInside: path) {
            close(document.path)
        }
    }

    // MARK: - Внутреннее

    /// Убрать вкладку (`remove` меняет списки) и, если она была выбрана, выбрать соседнюю:
    /// как в JetBrains — справа, иначе слева.
    private func removeTab(_ tab: EditorTab, remove: () -> Void) {
        let index = tabs.firstIndex(of: tab)
        remove()
        guard selectedTab == tab else { return }
        let remaining = tabs
        guard let index, !remaining.isEmpty else {
            selectedTab = nil
            return
        }
        selectedTab = remaining[min(index, remaining.count - 1)]
    }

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
