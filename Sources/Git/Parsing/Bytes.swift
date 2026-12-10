/// Байтовые утилиты разбора вывода git (вывод не обязан быть UTF-8).
extension Array where Element == UInt8 {
    var utf8String: String { String(decoding: self, as: UTF8.self) }

    func hasPrefix(_ prefix: String) -> Bool {
        let prefixBytes = Array(prefix.utf8)
        return count >= prefixBytes.count && self[..<prefixBytes.count].elementsEqual(prefixBytes)
    }

    func dropping(prefix: String) -> [UInt8] {
        Array(self[Swift.min(prefix.utf8.count, count)...])
    }
}

extension ArraySlice where Element == UInt8 {
    var utf8String: String { String(decoding: self, as: UTF8.self) }
}

enum GitText {
    /// Поля, разделённые NUL (вывод `-z`); пустой хвост после последнего NUL отбрасывается.
    static func nulFields(_ bytes: [UInt8]) -> [[UInt8]] {
        var fields = bytes.split(separator: 0, omittingEmptySubsequences: false).map(Array.init)
        if fields.last?.isEmpty == true { fields.removeLast() }
        return fields
    }

    /// Строки по `\n`; завершающий перевод строки не даёт пустой строки.
    static func lines(_ bytes: [UInt8]) -> [[UInt8]] {
        var lines = bytes.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: false).map(Array.init)
        if lines.last?.isEmpty == true { lines.removeLast() }
        return lines
    }

    /// Путь из вывода git: в кавычках — с C-экранированием, иначе как есть.
    static func unquotePath(_ bytes: [UInt8]) -> [UInt8] {
        guard bytes.count >= 2, bytes.first == UInt8(ascii: "\""), bytes.last == UInt8(ascii: "\"") else {
            return bytes
        }
        var result: [UInt8] = []
        var index = 1
        let end = bytes.count - 1
        while index < end {
            let byte = bytes[index]
            guard byte == UInt8(ascii: "\\"), index + 1 < end else {
                result.append(byte)
                index += 1
                continue
            }
            let next = bytes[index + 1]
            switch next {
            case UInt8(ascii: "n"): result.append(0x0A)
            case UInt8(ascii: "t"): result.append(0x09)
            case UInt8(ascii: "r"): result.append(0x0D)
            case UInt8(ascii: "a"): result.append(0x07)
            case UInt8(ascii: "b"): result.append(0x08)
            case UInt8(ascii: "f"): result.append(0x0C)
            case UInt8(ascii: "v"): result.append(0x0B)
            case UInt8(ascii: "0")...UInt8(ascii: "7"):
                var value = 0
                var digits = 0
                while digits < 3, index + 1 + digits < end,
                    (UInt8(ascii: "0")...UInt8(ascii: "7")).contains(bytes[index + 1 + digits])
                {
                    value = value * 8 + Int(bytes[index + 1 + digits] - UInt8(ascii: "0"))
                    digits += 1
                }
                result.append(UInt8(truncatingIfNeeded: value))
                index += 1 + digits
                continue
            default: result.append(next)
            }
            index += 2
        }
        return result
    }
}
