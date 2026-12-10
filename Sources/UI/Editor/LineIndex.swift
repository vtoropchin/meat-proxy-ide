import Core
import Foundation

/// Начала строк буфера в смещениях UTF-16 (как у `NSString`). Строки делятся по `\n` —
/// так же, как отметки на полях в Core. Строится за один проход, поиск строки — двоичный.
struct LineIndex: Equatable {
    /// Смещение начала каждой строки; первая строка начинается с 0.
    private(set) var starts: [Int] = [0]
    private(set) var length = 0

    init() {}

    init(_ string: NSString) {
        length = string.length
        var starts = [0]
        let chunk = 16_384
        var buffer = [unichar](repeating: 0, count: chunk)
        var location = 0
        while location < length {
            let count = min(chunk, length - location)
            buffer.withUnsafeMutableBufferPointer { pointer in
                string.getCharacters(pointer.baseAddress!, range: NSRange(location: location, length: count))
                for index in 0..<count where pointer[index] == 0x0A {
                    starts.append(location + index + 1)
                }
            }
            location += count
        }
        self.starts = starts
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
        let end = line + 1 < lineCount ? starts[line + 1] - 1 : length
        return min(start + position.column - 1, max(start, end))
    }
}
