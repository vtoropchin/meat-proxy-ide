import Foundation

/// Направление шага по изменениям: F7 — вперёд, ⇧F7 — назад.
public enum DiffStepDirection: Sendable, Equatable {
    case forward
    case backward
}

/// Что делает вьюер на F7 / ⇧F7.
public enum DiffStepOutcome: Sendable, Equatable {
    /// Перейти к блоку изменений этого файла.
    case moveToBlock(Int)
    /// Край файла, есть соседний: показать подсказку и взвести переход (следующее нажатие
    /// того же направления откроет файл).
    case arm(DiffStepDirection)
    /// Открыть соседний файл (на первом изменении при `.forward`, на последнем при `.backward`).
    case openNeighbor(DiffStepDirection)
    /// Дальше некуда: сигнал и сообщение.
    case atEdge(DiffStepDirection)
}

/// Переход по изменениям с выходом в соседний файл списка (как в PhpStorm): внутри файла —
/// `DiffNavigation`; на краю первое нажатие взводит переход, второе подряд открывает соседа.
/// Чистая модель: UI только исполняет результат и хранит `armed`.
public enum DiffFileStepping {
    /// - Parameters:
    ///   - document: показанный документ; `nil` (загрузка, ошибка) считается файлом без блоков.
    ///   - hasNeighbor: в этом направлении есть соседний файл списка.
    ///   - armed: направление, в котором переход взведён предыдущим нажатием (`nil` — не взведён).
    public static func step(
        _ direction: DiffStepDirection, current: Int?, row: Int, in document: DiffDocument?, layout: DiffLayout,
        hasNeighbor: Bool, armed: DiffStepDirection?
    ) -> DiffStepOutcome {
        guard let document, !document.blocks.isEmpty else {
            // Файл без изменений (бинарный, пустой, ошибка): сразу дальше, без взвода.
            return hasNeighbor ? .openNeighbor(direction) : .atEdge(direction)
        }
        let block: Int?
        switch direction {
        case .forward: block = DiffNavigation.next(after: current, row: row, in: document, layout: layout)
        case .backward: block = DiffNavigation.previous(before: current, row: row, in: document, layout: layout)
        }
        if let block { return .moveToBlock(block) }
        guard hasNeighbor else { return .atEdge(direction) }
        return armed == direction ? .openNeighbor(direction) : .arm(direction)
    }

    /// Соседний путь в списке файлов в порядке показа; `nil` — край списка или пути в списке нет.
    public static func neighbor(of path: RepoPath, in paths: [RepoPath], direction: DiffStepDirection) -> RepoPath? {
        guard let index = paths.firstIndex(of: path) else { return nil }
        let target = direction == .forward ? index + 1 : index - 1
        return paths.indices.contains(target) ? paths[target] : nil
    }

    /// Блок, на котором встаёт вьюер в только что открытом соседнем файле: первый при F7,
    /// последний при ⇧F7. `nil` — блоков нет.
    public static func entryBlock(for direction: DiffStepDirection, blockCount: Int) -> Int? {
        guard blockCount > 0 else { return nil }
        return direction == .forward ? 0 : blockCount - 1
    }

    /// Подсказка в строке счётчика: «Press F7 again to go to <файл>».
    public static func hint(for direction: DiffStepDirection, neighborName: String) -> String {
        String(localized: "Press \(direction == .forward ? "F7" : "⇧F7") again to go to \(neighborName)", table: "Core", comment: "Diff hint; first %@ is the key, second is the next file name")
    }

    /// Сообщение на краю списка файлов.
    public static func edgeMessage(for direction: DiffStepDirection) -> String {
        direction == .forward
            ? String(localized: "Last change in the last file", table: "Core", comment: "Diff navigation edge message")
            : String(localized: "First change in the first file", table: "Core", comment: "Diff navigation edge message")
    }
}
