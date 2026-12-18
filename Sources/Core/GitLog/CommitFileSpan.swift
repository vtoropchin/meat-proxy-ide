/// Файл в объединённом списке нескольких коммитов: границы его диффа.
public struct CommitFileSpan: Equatable, Sendable {
    /// Самый старый из выбранных коммитов, менявший файл: дифф начинается с его первого родителя.
    public var oldest: ObjectID
    /// Самый новый из выбранных коммитов, менявший файл: дифф заканчивается им.
    public var newest: ObjectID
    /// Прежний путь файла (переименование внутри диффа).
    public var oldPath: RepoPath?

    public init(oldest: ObjectID, newest: ObjectID, oldPath: RepoPath? = nil) {
        self.oldest = oldest
        self.newest = newest
        self.oldPath = oldPath
    }
}

/// Объединение файлов нескольких коммитов (решение C2).
public enum CommitFileUnion {
    public struct Result: Equatable, Sendable {
        public var files: [CommitFile]
        public var spans: [RepoPath: CommitFileSpan]

        public init(files: [CommitFile], spans: [RepoPath: CommitFileSpan]) {
            self.files = files
            self.spans = spans
        }
    }

    /// `perCommit` — коммиты от старого к новому с файлами каждого. Файл — по пути после изменения;
    /// вид изменения: добавлен, если самый старый его добавил; удалён, если самый новый удалил;
    /// переименован, если путь менялся; иначе изменён. Результат отсортирован по пути.
    public static func merge(_ perCommit: [(id: ObjectID, files: [CommitFile])]) -> Result {
        var byPath: [RepoPath: (file: CommitFile, span: CommitFileSpan)] = [:]
        for (id, files) in perCommit {
            for file in files {
                guard let existing = byPath[file.path] else {
                    byPath[file.path] = (file, CommitFileSpan(oldest: id, newest: id, oldPath: file.oldPath))
                    continue
                }
                var merged = existing.file
                var span = existing.span
                span.newest = id
                if span.oldPath == nil { span.oldPath = file.oldPath }
                merged.oldPath = span.oldPath
                if file.change == .deleted {
                    merged.change = .deleted
                } else if merged.change != .added {
                    merged.change = span.oldPath != nil ? .renamed : .modified
                }
                byPath[file.path] = (merged, span)
            }
        }
        let sorted = byPath.keys.sorted()
        return Result(
            files: sorted.compactMap { byPath[$0]?.file },
            spans: byPath.mapValues(\.span))
    }
}
