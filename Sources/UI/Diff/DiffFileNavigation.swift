import Core

/// Что встраивание даёт вьюеру для перехода к соседнему файлу списка на краю диффа (F7 / ⇧F7):
/// имя соседа и его открытие. Вьюер не знает ни коммитов, ни PR, ни списка файлов; встраивание
/// само выделяет открытый файл в своём списке (фокус остаётся в диффе).
public struct DiffFileNavigation {
    /// Имя файла-соседа в этом направлении; `nil` — соседа нет (край списка или файла нет в списке).
    public var neighborName: @MainActor (DiffStepDirection) -> String?
    /// Что отличает одного соседа от другого (имена файлов повторяются); по нему вьюер замечает,
    /// что сосед сменился после взвода. По умолчанию — имя.
    public var neighborID: @MainActor (DiffStepDirection) -> String?
    /// Открыть соседа во вьюере. Вызывается, только если `neighborName` для направления не `nil`.
    public var open: @MainActor (DiffStepDirection) -> Void

    public init(
        neighborName: @escaping @MainActor (DiffStepDirection) -> String?,
        neighborID: (@MainActor (DiffStepDirection) -> String?)? = nil,
        open: @escaping @MainActor (DiffStepDirection) -> Void
    ) {
        self.neighborName = neighborName
        self.neighborID = neighborID ?? neighborName
        self.open = open
    }
}
