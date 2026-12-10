/// Патч для `git apply --cached`: байты unified diff и направление применения.
public struct IndexPatch: Equatable, Sendable {
    public var bytes: [UInt8]
    /// Применять в обратную сторону (`--reverse`): так снимаются изменения с индекса.
    public var reverse: Bool
    /// Есть чанки без строк контекста (дифф прочитан с `contextLines: 0`): адаптер
    /// должен разрешить их явно (`git apply --unidiff-zero`).
    public var hasHunksWithoutContext: Bool

    public init(bytes: [UInt8], reverse: Bool, hasHunksWithoutContext: Bool = false) {
        self.bytes = bytes
        self.reverse = reverse
        self.hasHunksWithoutContext = hasHunksWithoutContext
    }

    public var text: String { String(decoding: bytes, as: UTF8.self) }
}

/// Строка чанка: номер чанка в `FileDiff.hunks` и строки в `DiffHunk.lines`.
public struct DiffLineID: Hashable, Sendable {
    public var hunk: Int
    public var line: Int

    public init(hunk: Int, line: Int) {
        self.hunk = hunk
        self.line = line
    }
}

/// Правило частичного коммита: из диффа и выбранных строк строит патч для индекса.
///
/// - `stage`: дифф `DiffTarget.workingTree` (индекс → рабочее дерево) применяется к индексу
///   вперёд. Невыбранные добавления выбрасываются, невыбранные удаления становятся контекстом.
/// - `unstage`: дифф `DiffTarget.staged` (HEAD → индекс) применяется к индексу обратно.
///   Невыбранные удаления выбрасываются, невыбранные добавления становятся контекстом.
///
/// Поддерживаются только изменённые текстовые файлы без смены режима; новый, удалённый,
/// переименованный и бинарный файл индексируются целиком (`IndexWriting.stage`/`unstage`).
public enum PatchBuilder {
    public enum Direction: Equatable, Sendable {
        case stage
        case unstage
    }

    public enum Failure: Error, Equatable, Sendable {
        /// Частичный выбор для такого файла не поддерживается.
        case unsupported(FileDiff.Change, isBinary: Bool)
        /// Выбрана строка, которой нет в диффе.
        case unknownLine(DiffLineID)
        /// Последняя строка файла без перевода строки осталась бы перед другими строками:
        /// выберите в этом чанке и удаление, и добавление последней строки.
        case incompleteLastLine(hunk: Int)
    }

    /// Патч из выбранных строк-изменений; контекстные строки в `selection` игнорируются.
    /// Ничего не выбрано — `nil`.
    public static func patch(
        for diff: FileDiff, selecting selection: Set<DiffLineID>, direction: Direction
    ) throws -> IndexPatch? {
        guard diff.change == .modified, !diff.isBinary, diff.oldMode == diff.newMode,
            let oldPath = diff.oldPath, let newPath = diff.newPath
        else {
            throw Failure.unsupported(diff.change, isBinary: diff.isBinary)
        }
        for id in selection {
            guard diff.hunks.indices.contains(id.hunk),
                diff.hunks[id.hunk].lines.indices.contains(id.line)
            else { throw Failure.unknownLine(id) }
        }

        var body: [UInt8] = []
        var hasHunksWithoutContext = false
        // Сдвиг стороны, которая меняется при применении, от уже выведенных чанков.
        var delta = 0
        for (hunkIndex, hunk) in diff.hunks.enumerated() {
            var lines: [(prefix: UInt8, line: DiffLine)] = []
            var hasChange = false
            for (lineIndex, line) in hunk.lines.enumerated() {
                let selected = selection.contains(DiffLineID(hunk: hunkIndex, line: lineIndex))
                switch (line.kind, direction, selected) {
                case (.context, _, _):
                    lines.append((space, line))
                case (.added, _, true):
                    lines.append((plus, line))
                    hasChange = true
                case (.removed, _, true):
                    lines.append((minus, line))
                    hasChange = true
                case (.added, .stage, false), (.removed, .unstage, false):
                    continue
                case (.removed, .stage, false), (.added, .unstage, false):
                    lines.append((space, line))
                }
            }
            guard hasChange else { continue }
            // Строка без `\n` в конце файла может быть только последней в своей стороне.
            for (position, entry) in lines.enumerated() where entry.line.missingNewline && entry.prefix == space {
                if lines[(position + 1)...].contains(where: { $0.prefix != minus }) {
                    throw Failure.incompleteLastLine(hunk: hunkIndex)
                }
            }

            let removed = lines.count { $0.prefix == minus }
            let added = lines.count { $0.prefix == plus }
            let context = lines.count - removed - added
            if context == 0 { hasHunksWithoutContext = true }
            let oldCount = context + removed
            let newCount = context + added
            let oldStart: Int
            let newStart: Int
            switch direction {
            case .stage:
                // Старая сторона (индекс) не меняется — её координаты исходные.
                oldStart = hunk.oldStart
                newStart = adjustedStart(anchor: oldStart, anchorCount: oldCount, count: newCount, delta: delta)
                delta += newCount - oldCount
            case .unstage:
                // Новая сторона (индекс) не меняется — при обратном применении ищется по ней.
                newStart = hunk.newStart
                oldStart = adjustedStart(anchor: newStart, anchorCount: newCount, count: oldCount, delta: -delta)
                delta += newCount - oldCount
            }

            body += Array("@@ -\(range(oldStart, oldCount)) +\(range(newStart, newCount)) @@".utf8)
            if !hunk.section.isEmpty {
                body += Array(" \(hunk.section)".utf8)
            }
            body.append(newline)
            for (prefix, line) in lines {
                body.append(prefix)
                body += line.bytes
                body.append(newline)
                if line.missingNewline {
                    body += Array("\\ No newline at end of file\n".utf8)
                }
            }
        }
        guard !body.isEmpty else { return nil }

        let a = quoted("a/" + oldPath.rawValue)
        let b = quoted("b/" + newPath.rawValue)
        var header = Array("diff --git ".utf8) + a + [space] + b + [newline]
        header += Array("--- ".utf8) + a + [newline]
        header += Array("+++ ".utf8) + b + [newline]
        return IndexPatch(
            bytes: header + body, reverse: direction == .unstage, hasHunksWithoutContext: hasHunksWithoutContext)
    }

    /// Все строки-изменения чанка (выбор чанка целиком).
    public static func changeLines(ofHunk hunkIndex: Int, in diff: FileDiff) -> Set<DiffLineID> {
        guard diff.hunks.indices.contains(hunkIndex) else { return [] }
        var ids = Set<DiffLineID>()
        for (lineIndex, line) in diff.hunks[hunkIndex].lines.enumerated() where line.kind != .context {
            ids.insert(DiffLineID(hunk: hunkIndex, line: lineIndex))
        }
        return ids
    }

    private static let space = UInt8(ascii: " ")
    private static let plus = UInt8(ascii: "+")
    private static let minus = UInt8(ascii: "-")
    private static let newline = UInt8(ascii: "\n")

    /// Начало диапазона по unified diff: у пустого диапазона — номер строки перед ним.
    private static func adjustedStart(anchor: Int, anchorCount: Int, count: Int, delta: Int) -> Int {
        var start = anchor + delta
        if anchorCount == 0 && count > 0 { start += 1 }
        if anchorCount > 0 && count == 0 { start -= 1 }
        return max(start, 0)
    }

    private static func range(_ start: Int, _ count: Int) -> String {
        count == 1 ? "\(start)" : "\(start),\(count)"
    }

    /// Имя файла в заголовке патча: всегда в кавычках по правилам git (C-экранирование).
    /// Байты не-ASCII (UTF-8) остаются как есть.
    static func quoted(_ path: String) -> [UInt8] {
        let backslash = UInt8(ascii: "\\")
        var result: [UInt8] = [UInt8(ascii: "\"")]
        for byte in path.utf8 {
            switch byte {
            case UInt8(ascii: "\""), backslash: result += [backslash, byte]
            case UInt8(ascii: "\t"): result += [backslash, UInt8(ascii: "t")]
            case UInt8(ascii: "\n"): result += [backslash, UInt8(ascii: "n")]
            case UInt8(ascii: "\r"): result += [backslash, UInt8(ascii: "r")]
            case 0..<0x20, 0x7F:
                let octal = String(byte, radix: 8)
                result.append(backslash)
                result += Array((String(repeating: "0", count: 3 - octal.count) + octal).utf8)
            default:
                result.append(byte)
            }
        }
        result.append(UInt8(ascii: "\""))
        return result
    }
}
