import Core

/// Что встраивание даёт вьюеру для перехода из диффа в файл (Jump to Source): проверка, что файл
/// есть, и открытие его в редакторе окна проекта. Вьюер сам файлы не читает и окон не знает.
public struct DiffSourceJumpAction {
    /// Файл рабочего дерева существует и открывается.
    public var exists: @MainActor (RepoPath) async -> Bool
    /// Открыть файл на строке (1-based) в постоянной вкладке, вывести окно проекта вперёд.
    public var open: @MainActor (RepoPath, Int) -> Void

    public init(
        exists: @escaping @MainActor (RepoPath) async -> Bool,
        open: @escaping @MainActor (RepoPath, Int) -> Void
    ) {
        self.exists = exists
        self.open = open
    }
}
