/// Rollback (⌥⌘Z): вернуть локальные изменения выбранных файлов к HEAD после подтверждения.
///
/// Что именно возвращается — `RollbackPlan`: изменения индекса снимаются, файлы из HEAD
/// восстанавливаются в рабочем дереве. Неотслеживаемые файлы и конфликты не трогаются
/// (их удаление необратимо, а конфликт решается в своей панели).
@MainActor
public enum RollbackChanges {
    /// Записи статуса, которые Rollback вернёт к HEAD. Путь каталога (из дерева проекта)
    /// выбирает изменения внутри него; пустой путь — корень, весь репозиторий.
    public static func entries(for paths: [RepoPath], in status: WorkingTreeStatus?) -> [StatusEntry] {
        let wanted = paths.map(\.rawValue)
        return (status?.entries ?? []).filter { entry in
            guard let kind = CommitFileStatus(entry), kind != .untracked, kind != .conflicted else { return false }
            // Переименование относится к выбору и по новому, и по исходному пути: план трогает оба.
            let touched = [entry.path, entry.originalPath].compactMap { $0?.rawValue }
            return wanted.contains { selected in
                touched.contains { selected.isEmpty || $0 == selected || $0.hasPrefix(selected + "/") }
            }
        }
    }

    /// Спросить подтверждение со списком файлов и вернуть их к HEAD. Возвращает число
    /// возвращённых файлов: 0 — откатывать нечего или пользователь отказался.
    @discardableResult
    public static func run(
        _ paths: [RepoPath], in repository: Repository, confirm: @MainActor ([RepoPath]) async -> Bool
    ) async throws -> Int {
        let entries = entries(for: paths, in: repository.status)
        guard !entries.isEmpty, await confirm(entries.map(\.path)) else { return 0 }
        try await perform(entries, in: repository)
        return entries.count
    }

    /// Вернуть к HEAD уже подтверждённые записи статуса.
    public static func perform(_ entries: [StatusEntry], in repository: Repository) async throws {
        let plan = RollbackPlan(entries: entries)
        if !plan.unstage.isEmpty { try await repository.unstage(plan.unstage) }
        if !plan.restore.isEmpty { try await repository.discardWorkingTreeChanges(plan.restore) }
    }
}
