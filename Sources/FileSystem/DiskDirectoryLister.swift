import Core
import Foundation

/// Чтение каталогов с диска (порт `DirectoryListing`). Чтение — вне главного потока.
public struct DiskDirectoryLister: DirectoryListing {
    public init() {}

    public func entries(atPath path: String) async throws -> [DirectoryEntry] {
        try await Task.detached(priority: .userInitiated) {
            try Self.list(path)
        }.value
    }

    static func list(_ path: String) throws -> [DirectoryEntry] {
        // Каталог за символической ссылкой: перечисление по ссылке пустое, нужна её цель.
        let directory = URL(fileURLWithPath: path, isDirectory: true).resolvingSymlinksInPath()
        let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey]
        let urls: [URL]
        do {
            urls = try FileManager.default.contentsOfDirectory(
                at: directory, includingPropertiesForKeys: keys, options: [])
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return []
        }
        return urls.map { url in
            let values = try? url.resourceValues(forKeys: Set(keys))
            var isDirectory = values?.isDirectory ?? false
            if values?.isSymbolicLink == true {
                // Симлинк на каталог показывается каталогом: цель — по разрешённой ссылке.
                let target = try? url.resolvingSymlinksInPath().resourceValues(forKeys: [.isDirectoryKey])
                isDirectory = target?.isDirectory ?? false
            }
            return DirectoryEntry(
                name: url.lastPathComponent, isDirectory: isDirectory, isSymbolicLink: values?.isSymbolicLink == true)
        }
    }
}
