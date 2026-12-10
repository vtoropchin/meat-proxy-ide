/// Состояние флажка блока изменений.
public enum SelectionState: Equatable, Sendable {
    case off
    case on
    /// Выбрана часть строк блока.
    case mixed
}

/// Выбор строк диффа для частичного коммита. Флажки во вьюере стоят на блоках изменений,
/// а хранится выбор строками (`DiffLineID`) — то, что принимает `PatchBuilder`.
public struct DiffSelection: Equatable, Sendable {
    public private(set) var lines: Set<DiffLineID>

    public init(lines: Set<DiffLineID> = []) {
        self.lines = lines
    }

    /// Выбраны все изменения документа (так файл попадает в коммит по умолчанию).
    public static func all(in document: DiffDocument) -> DiffSelection {
        DiffSelection(lines: Set(document.blocks.flatMap(\.lines)))
    }

    public var isEmpty: Bool { lines.isEmpty }

    public func state(of block: Int, in document: DiffDocument) -> SelectionState {
        let blockLines = document.blocks[block].lines
        let selected = blockLines.count { lines.contains($0) }
        if selected == 0 { return .off }
        return selected == blockLines.count ? .on : .mixed
    }

    /// Флажок блока: выключенный и частичный включаются целиком, включённый выключается.
    public mutating func toggle(block: Int, in document: DiffDocument) {
        let blockLines = document.blocks[block].lines
        if state(of: block, in: document) == .on {
            lines.subtract(blockLines)
        } else {
            lines.formUnion(blockLines)
        }
    }

    public mutating func set(block: Int, selected: Bool, in document: DiffDocument) {
        if selected {
            lines.formUnion(document.blocks[block].lines)
        } else {
            lines.subtract(document.blocks[block].lines)
        }
    }

    /// Патч выбранных строк для индекса.
    ///
    /// Документ построен из диффа HEAD → рабочее дерево (`DiffSource.workingTree`), поэтому
    /// патч применяется вперёд к индексу, совпадающему с HEAD по этому файлу: перед
    /// `IndexWriting.applyToIndex` файл снимается с индекса (`unstage`). Ничего не выбрано — `nil`.
    public func indexPatch(for document: DiffDocument) throws -> IndexPatch? {
        try PatchBuilder.patch(for: document.diff, selecting: lines, direction: .stage)
    }
}

extension DiffSelection {
    /// Перенос выбора на перечитанный документ (файл изменился на диске): блок с тем же
    /// содержимым (вид и строки) сохраняет выбор построчно, новый блок выбирается целиком —
    /// как по умолчанию. Так перечитывание не включает обратно снятые пользователем блоки.
    public func carried(from old: DiffDocument, to new: DiffDocument) -> DiffSelection {
        typealias Key = [String]
        func key(_ block: ChangeBlock, in document: DiffDocument) -> Key {
            [String(describing: block.kind)] + block.lines.map { id in
                let line = document.diff.hunks[id.hunk].lines[id.line]
                return (line.kind == .removed ? "-" : "+") + line.text
            }
        }
        var available: [Key: [Int]] = [:]
        for index in old.blocks.indices {
            available[key(old.blocks[index], in: old), default: []].append(index)
        }
        var result = Set<DiffLineID>()
        for block in new.blocks {
            let blockKey = key(block, in: new)
            guard var candidates = available[blockKey], !candidates.isEmpty else {
                result.formUnion(block.lines)
                continue
            }
            let match = candidates.removeFirst()
            available[blockKey] = candidates
            for (position, id) in block.lines.enumerated() where lines.contains(old.blocks[match].lines[position]) {
                result.insert(id)
            }
        }
        return DiffSelection(lines: result)
    }
}

/// Что из файла идёт в коммит — то, что вьюер сообщает панели коммита.
public enum DiffCommitScope: Equatable, Sendable {
    /// Коммитить нечего: коммит из истории, изменений нет или дифф не загрузился.
    case none
    /// Частичный выбор для этого файла невозможен (новый, удалённый, переименованный,
    /// бинарный, смена режима): файл индексируется только целиком (`IndexWriting.stage`).
    case wholeFile
    /// Выбранные строки; пустой выбор — пользователь снял все флажки.
    case lines(DiffSelection)
}
