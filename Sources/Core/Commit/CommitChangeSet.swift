import Foundation

/// Что войдёт в коммит панели: выбранные файлы целиком и выбранные строки файлов.
///
/// Коммит набора не трогает индекс пользователя: адаптер собирает дерево коммита во
/// временном индексе от HEAD (целые файлы — из рабочего дерева, строки — патчем
/// `IndexPatch` из диффа HEAD → рабочее дерево), а в настоящем индексе после коммита
/// выравнивает с новым HEAD только записи закоммиченных путей (`paths`).
public struct CommitChangeSet: Equatable, Sendable {
    public enum Content: Equatable, Sendable {
        /// Файл как в рабочем дереве: изменённый, новый, удалённый (`git add -A`).
        case wholeFile
        /// Выбранные строки: патч для индекса, совпадающего с HEAD по этому файлу.
        case patch(IndexPatch)
    }

    public struct File: Equatable, Sendable {
        public var path: RepoPath
        /// Исходный путь переименования: его удаление тоже входит в коммит.
        public var originalPath: RepoPath?
        public var content: Content

        public init(path: RepoPath, originalPath: RepoPath? = nil, content: Content = .wholeFile) {
            self.path = path
            self.originalPath = originalPath
            self.content = content
        }
    }

    public var files: [File]

    public init(files: [File] = []) {
        self.files = files
    }

    public var isEmpty: Bool { files.isEmpty }

    /// Все пути, которые меняет коммит (включая исходные пути переименований), без повторов.
    public var paths: [RepoPath] {
        var seen = Set<RepoPath>()
        var result: [RepoPath] = []
        for file in files {
            for path in [file.originalPath, file.path].compactMap({ $0 }) where seen.insert(path).inserted {
                result.append(path)
            }
        }
        return result
    }
}

extension CommitWriting {
    /// Клиент без поддержки коммита набора (фейки в тестах других функций) сообщает ошибку.
    /// Адаптер git реализует метод сам.
    public func commit(_ changes: CommitChangeSet, message: String, options: CommitOptions) async throws -> ObjectID {
        throw GitError(kind: .commandFailed, arguments: ["commit"], message: String(localized: "commit of a change set is not supported", table: "Core", comment: "Error: the git adapter lacks this operation"))
    }
}
