import Core
import Foundation

/// Чтение файлов с диска (порт `FileContentReading`). Чтение — вне главного потока.
public struct DiskFileReader: FileContentReading {
    public init() {}

    public func contents(atPath path: String) async throws -> [UInt8]? {
        try await Task.detached(priority: .userInitiated) {
            do {
                return Array(try Data(contentsOf: URL(fileURLWithPath: path), options: .mappedIfSafe))
            } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
                return nil
            }
        }.value
    }
}
