/// Правило выбора строки в списке недавних проектов Welcome-окна.
public enum RecentProjectsSelection {
    /// Выбор после удаления `removed` из `projects` (список до удаления): у выбранной строки —
    /// следующая, иначе предыдущая, иначе `nil`; удаление другой строки выбор не меняет.
    public static func after(
        removing removed: ProjectLocation, from projects: [ProjectLocation], selection: ProjectLocation?
    ) -> ProjectLocation? {
        guard selection == removed else { return selection }
        guard let index = projects.firstIndex(of: removed) else { return nil }
        if index + 1 < projects.count { return projects[index + 1] }
        if index > 0 { return projects[index - 1] }
        return nil
    }
}
