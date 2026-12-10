import Core
import Foundation

/// Чтение файлов с диска (порт `FileContentReading`). Чтение — вне главного потока.
public struct DiskFileReader: FileContentReading {
    public init() {}

    public func contents(atPath path: String) async throws -> [UInt8]? {
        try await Task.detached(priority: .userInitiated) {
            do {
                // Без отображения в память: файл, который читается сразу после события, могут
                // в этот момент обрезать снаружи, а доступ к отображённым страницам за новым
                // концом файла — SIGBUS.
                return Array(try Data(contentsOf: URL(fileURLWithPath: path), options: []))
            } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
                return nil
            }
        }.value
    }
}
