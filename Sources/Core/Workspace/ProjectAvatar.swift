/// Аватар проекта (заголовок окна, попап проектов): две буквы и цвет из фиксированной палитры.
public enum ProjectAvatar {
    /// Первые буквы двух первых частей имени (части — по `-`, `_`, `.`, пробелу и границам camelCase),
    /// у имени из одной части — две первые буквы. Верхний регистр; имя без букв и цифр — «?».
    public static func initials(of name: String) -> String {
        let words = words(of: name)
        let letters: String
        if words.count >= 2 {
            letters = String(words[0].prefix(1)) + String(words[1].prefix(1))
        } else {
            letters = words.first.map { String($0.prefix(2)) } ?? "?"
        }
        return letters.uppercased()
    }

    /// Номер цвета палитры из `count` цветов по пути проекта. FNV-1a, а не `Hasher`:
    /// `hashValue` меняется между запусками.
    public static func colorIndex(forPath path: String, count: Int) -> Int {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in path.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100_0000_01b3
        }
        return Int(hash % UInt64(max(1, count)))
    }

    private static func words(of name: String) -> [String] {
        let characters = Array(name)
        var words: [String] = []
        var current = ""
        for (index, character) in characters.enumerated() {
            guard character.isLetter || character.isNumber else {
                if !current.isEmpty { words.append(current) }
                current = ""
                continue
            }
            if !current.isEmpty, character.isUppercase {
                let previous = characters[index - 1]
                let nextIsLowercase = index + 1 < characters.count && characters[index + 1].isLowercase
                // «meat|Proxy», «Proxy|IDE», «IDE|Tools».
                if !previous.isUppercase || nextIsLowercase {
                    words.append(current)
                    current = ""
                }
            }
            current.append(character)
        }
        if !current.isEmpty { words.append(current) }
        return words
    }
}
