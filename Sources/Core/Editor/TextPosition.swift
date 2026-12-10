/// Позиция в тексте для перехода: строка и колонка, обе с единицы (как видит пользователь).
public struct TextPosition: Equatable, Sendable {
    public var line: Int
    public var column: Int

    public init(line: Int, column: Int = 1) {
        self.line = max(1, line)
        self.column = max(1, column)
    }

    /// Ввод диалога «Go to Line» (⌘L): `строка` или `строка:колонка`, пробелы по краям
    /// допустимы. Иное — `nil`.
    public static func parse(_ input: String) -> TextPosition? {
        let parts = input.split(separator: ":", omittingEmptySubsequences: false)
            .map { $0.trimmingWhitespace() }
        guard (1...2).contains(parts.count), let line = Int(parts[0]), line >= 1 else { return nil }
        if parts.count == 1 { return TextPosition(line: line) }
        guard let column = Int(parts[1]), column >= 1 else { return nil }
        return TextPosition(line: line, column: column)
    }
}

extension Substring {
    fileprivate func trimmingWhitespace() -> Substring {
        var result = self
        while result.first?.isWhitespace == true { result.removeFirst() }
        while result.last?.isWhitespace == true { result.removeLast() }
        return result
    }
}

extension RepositoryRoot {
    /// Путь файла относительно корня (перетаскивание файла в редактор). Файл вне рабочего
    /// дерева или сам корень — `nil`. Пути сравниваются как есть, без разрешения ссылок.
    public func relativePath(ofFile absolutePath: String) -> RepoPath? {
        var root = path
        while root.count > 1, root.hasSuffix("/") { root.removeLast() }
        let prefix = root == "/" ? "/" : root + "/"
        guard absolutePath.hasPrefix(prefix) else { return nil }
        let relative = String(absolutePath.dropFirst(prefix.count))
        let components = relative.split(separator: "/", omittingEmptySubsequences: true)
        guard !components.isEmpty, !components.contains(where: { $0 == ".." || $0 == "." }) else { return nil }
        return RepoPath(components.joined(separator: "/"))
    }
}
