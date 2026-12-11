/// Автосохранение редактора, как в PhpStorm: несохранённые правки записываются на диск после
/// паузы в наборе (`idleDelay` без правок) и когда окно теряет фокус (`saveNow()`).
///
/// Запись — тем же путём, что ⌘S (`EditorSession.save`): монитор открытых файлов узнаёт
/// отпечаток записанного (`didSave`), и своё сохранение не считается внешним изменением.
/// Не сохраняются вкладки, где решение за пользователем:
/// - файл удалён с диска вне редактора (запись воскресила бы его);
/// - внешнее изменение при несохранённых правках ждёт ответа в баннере (`isBlocked`):
///   запись молча выбрала бы «мою» версию.
/// Пока `isPaused` (например, открыт лист «Сохранить?»), автосохранение не пишет.
@MainActor
public final class EditorAutosave {
    /// Пауза в наборе до записи.
    public nonisolated static let defaultIdleDelay: Duration = .seconds(3)

    private weak var session: EditorSession?
    private let idleDelay: Duration
    private let isBlocked: @MainActor (RepoPath) -> Bool
    private let isPaused: @MainActor () -> Bool
    private let didSave: @MainActor () async -> Void
    private let sleep: @Sendable (Duration) async throws -> Void
    private var idleTask: Task<Void, Never>?

    /// - Parameters:
    ///   - session: вкладки редактора; хранится слабо (сессия держит автосохранение).
    ///   - isBlocked: путь нельзя сохранять без решения пользователя (конфликт с диском).
    ///   - isPaused: сейчас не сохранять ничего.
    ///   - didSave: после записи хотя бы одного файла (перечитать состояние репозитория).
    ///   - sleep: ожидание паузы; в тестах — управляемое.
    public init(
        session: EditorSession, idleDelay: Duration = EditorAutosave.defaultIdleDelay,
        isBlocked: @escaping @MainActor (RepoPath) -> Bool = { _ in false },
        isPaused: @escaping @MainActor () -> Bool = { false },
        didSave: @escaping @MainActor () async -> Void = {},
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.session = session
        self.idleDelay = idleDelay
        self.isBlocked = isBlocked
        self.isPaused = isPaused
        self.didSave = didSave
        self.sleep = sleep
    }

    /// Буфер изменён: отсчёт паузы начинается заново.
    public func bufferEdited() {
        idleTask?.cancel()
        let delay = idleDelay
        let sleep = sleep
        idleTask = Task { [weak self] in
            do { try await sleep(delay) } catch { return }
            guard !Task.isCancelled, let self else { return }
            self.idleTask = nil
            await self.save()
        }
    }

    /// Сохранить сейчас (окно потеряло фокус); отложенное сохранение больше не нужно.
    public func saveNow() async {
        cancel()
        await save()
    }

    /// Снять отложенное сохранение (окно закрывается).
    public func cancel() {
        idleTask?.cancel()
        idleTask = nil
    }

    /// Ждёт ли автосохранение паузы в наборе.
    public var isScheduled: Bool { idleTask != nil }

    /// Пути, которые автосохранение записало бы сейчас.
    public var pendingPaths: [RepoPath] {
        guard let session, !isPaused() else { return [] }
        return session.unsavedDocuments
            .filter { $0.isEditable && !$0.isDeletedOnDisk && !$0.isSaving && !isBlocked($0.path) }
            .map(\.path)
    }

    private func save() async {
        guard let session else { return }
        var saved = false
        for path in pendingPaths where await session.save(path) {
            saved = true
        }
        if saved { await didSave() }
    }
}
