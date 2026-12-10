import Core
import Foundation

/// Начала строк буфера в смещениях UTF-16 (как у `NSString`). Строки делятся по `\n` —
/// так же, как отметки на полях в Core. Строится за один проход, поиск строки — двоичный.
struct LineIndex: Equatable {
    /// Смещение начала каждой строки; первая строка начинается с 0.
    private(set) var starts: [Int] = [0]
    /// Строки, оканчивающиеся на `\r\n` (индексы): их конец — перед `\r`.
    private(set) var crlfLines: Set<Int> = []
    private(set) var length = 0
    /// Ширина самой длинной строки в знакоместах моноширинного шрифта, с запасом: табуляция —
    /// до 8, не-ASCII (CJK, эмодзи) — 2. Задаёт ширину текста без переноса строк.
    private(set) var widestLineColumns = 0

    init() {}

    init(_ string: NSString) {
        length = string.length
        var starts = [0]
        var crlf: Set<Int> = []
        var previous: unichar = 0
        var columns = 0
        var widest = 0
        let chunk = 16_384
        var buffer = [unichar](repeating: 0, count: chunk)
        var location = 0
        while location < length {
            let count = min(chunk, length - location)
            buffer.withUnsafeMutableBufferPointer { pointer in
                string.getCharacters(pointer.baseAddress!, range: NSRange(location: location, length: count))
                for index in 0..<count {
                    let character = pointer[index]
                    if character == 0x0A {
                        if previous == 0x0D { crlf.insert(starts.count - 1) }
                        starts.append(location + index + 1)
                        widest = max(widest, columns)
                        columns = 0
                    } else if character == 0x09 {
                        columns += 8
                    } else if character >= 0x80 {
                        // Суррогатная пара — два UTF-16: символ вне BMP считается за 4 знакоместа.
                        columns += 2
                    } else if character != 0x0D {
                        columns += 1
                    }
                    previous = character
                }
            }
            location += count
        }
        self.starts = starts
        crlfLines = crlf
        widestLineColumns = max(widest, columns)
    }

    var lineCount: Int { starts.count }

    /// Строка (с нуля), которой принадлежит смещение.
    func line(containing offset: Int) -> Int {
        var low = 0
        var high = starts.count - 1
        while low < high {
            let mid = (low + high + 1) / 2
            if starts[mid] <= offset { low = mid } else { high = mid - 1 }
        }
        return low
    }

    /// Смещение позиции «строка:колонка» (с единицы); выход за границы прижимается к ним.
    func offset(of position: TextPosition) -> Int {
        let line = min(position.line, lineCount) - 1
        let start = starts[line]
        // Конец строки — перед переводом строки (`\n` или `\r\n`): каретка не встаёт внутрь CRLF.
        let end = line + 1 < lineCount ? starts[line + 1] - (crlfLines.contains(line) ? 2 : 1) : length
        return min(start + position.column - 1, max(start, end))
    }
}
