import CryptoKit
import Core
import Foundation

/// Открывает хранилище индекса проекта: файл `<каталог>/<sha256 пути корня>.sqlite`.
public struct SymbolStoreOpener: SymbolIndexStoreOpening {
    public let directory: URL

    /// `directory` — каталог файлов индекса (в тестах — временный).
    public init(directory: URL) {
        self.directory = directory
    }

    /// Каталог по умолчанию: `~/Library/Caches/<bundle id>/SymbolIndex`.
    public static func userCache(bundleIdentifier: String) -> SymbolStoreOpener {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory() + "/Library/Caches")
        return SymbolStoreOpener(directory: caches.appendingPathComponent(bundleIdentifier).appendingPathComponent("SymbolIndex"))
    }

    /// Путь файла хранилища корня.
    public func fileURL(for root: RepositoryRoot) -> URL {
        let digest = SHA256.hash(data: Data(root.path.utf8)).map { String(format: "%02x", $0) }.joined()
        return directory.appendingPathComponent(digest + ".sqlite")
    }

    public func openStore(for root: RepositoryRoot) async throws -> any SymbolIndexStoring {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return try SQLiteSymbolStore(path: fileURL(for: root).path)
    }
}
