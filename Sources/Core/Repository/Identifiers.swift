/// Идентификатор объекта git (SHA-1 или SHA-256) в шестнадцатеричном виде.
public struct ObjectID: Hashable, Sendable, Comparable, CustomStringConvertible {
    public let hex: String

    public init(_ hex: String) {
        self.hex = hex
    }

    /// Короткая форма для показа пользователю.
    public func short(_ length: Int = 8) -> String { String(hex.prefix(length)) }

    public var description: String { hex }

    public static func < (lhs: ObjectID, rhs: ObjectID) -> Bool { lhs.hex < rhs.hex }
}

/// Путь файла относительно корня рабочего дерева, в форме git: через `/`, без `./`.
public struct RepoPath: Hashable, Sendable, Comparable, CustomStringConvertible,
    ExpressibleByStringLiteral
{
    public let rawValue: String

    public init(_ rawValue: String) {
        self.rawValue = rawValue
    }

    public init(stringLiteral value: String) {
        self.rawValue = value
    }

    /// Последний компонент пути.
    public var fileName: String {
        rawValue.split(separator: "/", omittingEmptySubsequences: false).last.map(String.init) ?? rawValue
    }

    public var description: String { rawValue }

    public static func < (lhs: RepoPath, rhs: RepoPath) -> Bool { lhs.rawValue < rhs.rawValue }
}

/// Абсолютный путь корня рабочего дерева репозитория.
public struct RepositoryRoot: Hashable, Sendable, CustomStringConvertible {
    public let path: String

    public init(path: String) {
        self.path = path
    }

    /// Имя каталога репозитория (для заголовков окон и списка недавних).
    public var name: String {
        path.split(separator: "/").last.map(String.init) ?? path
    }

    public var description: String { path }
}
