import Core
import Foundation

/// Файлы папки без git (порт `ProjectFileListing`): обход каталога с диска.
///
/// `.gitignore` не применяется. Пропускаются `.git`, `.hg`, `.svn` и `.DS_Store`; ссылки на
/// каталоги не обходятся, ссылки на файлы — файлы. Не больше `limit` файлов: огромная папка
/// (домашний каталог) даёт обрезанный список, а не зависание. Нечитаемые подкаталоги пропускаются.
public struct DiskProjectFileListing: ProjectFileListing {
    public static let defaultLimit = 50_000

    public let root: RepositoryRoot
    public let limit: Int

    public init(root: RepositoryRoot, limit: Int = DiskProjectFileListing.defaultLimit) {
        self.root = root
        self.limit = limit
    }

    public func projectFiles() async throws -> [RepoPath] {
        let task = Task.detached(priority: .userInitiated) { [root, limit] in
            try Self.walk(root: root.path, limit: limit)
        }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    /// Обход в ширину: при обрезке остаются файлы верхних уровней. Порядок — по пути.
    static func walk(root: String, limit: Int) throws -> [RepoPath] {
        let manager = FileManager.default
        let base = root.hasSuffix("/") ? String(root.dropLast()) : root
        // Корень обязан читаться: иначе пустой список выглядел бы как пустой проект.
        _ = try manager.contentsOfDirectory(atPath: base.isEmpty ? "/" : base)
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey, .isRegularFileKey]
        var files: [RepoPath] = []
        var queue = [""]
        var next = 0
        while next < queue.count, files.count < limit {
            try Task.checkCancellation()
            let relative = queue[next]
            next += 1
            let directory = URL(fileURLWithPath: relative.isEmpty ? base + "/" : base + "/" + relative, isDirectory: true)
            guard
                let entries = try? manager.contentsOfDirectory(
                    at: directory, includingPropertiesForKeys: Array(keys), options: [])
            else { continue }
            for url in entries.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                let name = url.lastPathComponent
                if name == ".DS_Store" || FolderWatchingRules.metadataNames.contains(name) { continue }
                let path = relative.isEmpty ? name : relative + "/" + name
                guard let values = try? url.resourceValues(forKeys: keys) else { continue }
                if values.isSymbolicLink == true {
                    var isDirectory: ObjCBool = false
                    guard manager.fileExists(atPath: url.path, isDirectory: &isDirectory), !isDirectory.boolValue
                    else { continue }
                } else if values.isDirectory == true {
                    queue.append(path)
                    continue
                } else if values.isRegularFile != true {
                    continue
                }
                files.append(RepoPath(path))
                if files.count >= limit { break }
            }
        }
        return files.sorted { $0.rawValue < $1.rawValue }
    }
}
