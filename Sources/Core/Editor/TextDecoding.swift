/// Правила открытия файла в редакторе: что показывать текстом, что только читать,
/// что заменять заглушкой.
public struct TextDecodingPolicy: Equatable, Sendable {
    /// Файлы больше — только чтение (правка большого файла в NSTextView неудобна и дорога).
    public var readOnlyThreshold: Int
    /// Файлы больше — не загружаются, заглушка.
    public var maxBytes: Int
    /// Сколько первых байтов проверяется на NUL (признак бинарного файла, как у git).
    public var binaryProbeLength: Int

    public init(readOnlyThreshold: Int, maxBytes: Int, binaryProbeLength: Int = 8000) {
        self.readOnlyThreshold = readOnlyThreshold
        self.maxBytes = maxBytes
        self.binaryProbeLength = binaryProbeLength
    }

    public static let `default` = TextDecodingPolicy(readOnlyThreshold: 2 << 20, maxBytes: 16 << 20)

    /// Разобрать прочитанный файл.
    public func decode(_ read: FileReadResult) -> EditorContent {
        switch read {
        case .tooLarge(let size):
            return .unsupported(.tooLarge(size: size))
        case .content(let bytes):
            return decode(bytes)
        }
    }

    public func decode(_ bytes: [UInt8]) -> EditorContent {
        if bytes.count > maxBytes {
            return .unsupported(.tooLarge(size: bytes.count))
        }
        if bytes.prefix(binaryProbeLength).contains(0) {
            return .unsupported(.binary)
        }
        let hasBOM = bytes.starts(with: TextEncoding.utf8BOM)
        let body = hasBOM ? bytes.dropFirst(TextEncoding.utf8BOM.count) : bytes[...]
        guard let text = String(validating: body, as: UTF8.self) else {
            return .unsupported(.notUTF8)
        }
        let encoding = TextEncoding(byteOrderMark: hasBOM)
        return .text(text, encoding: encoding, readOnly: bytes.count > readOnlyThreshold)
    }
}

/// Кодировка файла, которую нужно сохранить при записи. Окончания строк остаются в тексте
/// как есть (`\n`, `\r\n`) и записываются обратно без преобразования.
public struct TextEncoding: Equatable, Sendable {
    static let utf8BOM: [UInt8] = [0xEF, 0xBB, 0xBF]

    /// Файл начинался с UTF-8 BOM.
    public var byteOrderMark: Bool

    public init(byteOrderMark: Bool = false) {
        self.byteOrderMark = byteOrderMark
    }

    public func encode(_ text: String) -> [UInt8] {
        (byteOrderMark ? Self.utf8BOM : []) + Array(text.utf8)
    }
}

/// Содержимое вкладки редактора.
public enum EditorContent: Equatable, Sendable {
    case text(String, encoding: TextEncoding, readOnly: Bool)
    case unsupported(UnsupportedReason)
}

/// Почему файл показан заглушкой.
public enum UnsupportedReason: Equatable, Sendable {
    case binary
    case notUTF8
    case tooLarge(size: Int)
}
