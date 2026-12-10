/// Список файлов проекта для поиска (⇧⇧ / ⇧⌘O): отслеживаемые и неотслеживаемые,
/// без игнорируемых. Реализация — адаптер git (`git ls-files`), без индексатора.
public protocol ProjectFileListing: Sendable {
    func projectFiles() async throws -> [RepoPath]
}
