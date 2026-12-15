import Core
import Foundation

/// Отпечаток обычного файла рабочего дерева (порт `SourceFileStatting`): время изменения и размер.
/// Вызов выполняется вне главного потока; папка, ссылка в никуда и отсутствующий файл — `nil`.
public struct DiskFileStat: SourceFileStatting {
    public let root: RepositoryRoot

    public init(root: RepositoryRoot) {
        self.root = root
    }

    public func fingerprint(of path: RepoPath) async -> SourceFingerprint? {
        let url = URL(fileURLWithPath: root.path, isDirectory: true).appendingPathComponent(path.rawValue)
        return await Task.detached(priority: .utility) {
            guard
                let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .contentModificationDateKey, .fileSizeKey]),
                values.isRegularFile == true, let modified = values.contentModificationDate, let size = values.fileSize
            else { return nil }
            return SourceFingerprint(modified: modified.timeIntervalSince1970, size: size)
        }.value
    }
}
