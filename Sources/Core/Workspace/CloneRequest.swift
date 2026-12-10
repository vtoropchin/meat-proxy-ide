/// Запрос на клонирование: адрес удалённого репозитория и папка, в которую кладётся клон.
public struct CloneRequest: Equatable, Sendable {
    public let remoteURL: String
    public let parentDirectory: String

    public init(remoteURL: String, parentDirectory: String) {
        self.remoteURL = remoteURL.trimmingWhitespace()
        self.parentDirectory = parentDirectory
    }

    /// Имя папки клона, как его выбирает `git clone`: последний сегмент адреса без `.git`.
    /// `nil` — из адреса имя не извлечь (пустой адрес или один разделитель).
    public var directoryName: String? {
        var trimmed = Substring(remoteURL)
        while let last = trimmed.last, last == "/" || last == "\\" {
            trimmed = trimmed.dropLast()
        }
        if trimmed.hasSuffix(".git") {
            trimmed = trimmed.dropLast(4)
        }
        while trimmed.last == "/" {
            trimmed = trimmed.dropLast()
        }
        // scp-подобный адрес git@host:owner/repo делит сегменты и двоеточием.
        guard let segment = trimmed.split(whereSeparator: { $0 == "/" || $0 == ":" }).last else {
            return nil
        }
        let name = String(segment)
        return name.isEmpty || name == "." || name == ".." ? nil : name
    }

    /// Полный путь будущего клона; `nil`, если имя папки не извлечь.
    public var destination: ProjectLocation? {
        guard let name = directoryName else { return nil }
        let parent = parentDirectory.hasSuffix("/") ? String(parentDirectory.dropLast()) : parentDirectory
        return ProjectLocation(path: parent + "/" + name)
    }
}

extension String {
    func trimmingWhitespace() -> String {
        let isSpace: (Character) -> Bool = { $0.isWhitespace }
        guard let start = firstIndex(where: { !isSpace($0) }),
              let end = lastIndex(where: { !isSpace($0) }) else { return "" }
        return String(self[start...end])
    }
}
