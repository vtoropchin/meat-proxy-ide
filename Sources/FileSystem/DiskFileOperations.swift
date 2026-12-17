import Core
import Darwin
import Foundation

/// Файловые операции дерева проекта на диске (порт `FileOperating`). Выполняются вне главного
/// потока. Ссылки не разрешаются: копируется и перемещается сама ссылка.
public struct DiskFileOperations: FileOperating {
    private let trash: @Sendable (URL) throws -> Void

    /// - Parameter trash: перемещение в корзину; тесты подменяют, чтобы не трогать настоящую.
    public init(
        trash: @escaping @Sendable (URL) throws -> Void = {
            try FileManager.default.trashItem(at: $0, resultingItemURL: nil)
        }
    ) {
        self.trash = trash
    }

    public func kind(atPath path: String) async -> FileItemKind? {
        await Task.detached(priority: .userInitiated) { Self.kind(path) }.value
    }

    public func canonicalPath(ofDirectory path: String) async -> String? {
        await Task.detached(priority: .userInitiated) { () -> String? in
            guard let resolved = realpath(path, nil) else { return nil }
            defer { free(resolved) }
            let real = String(cString: resolved)
            guard Self.kind(real) == .directory else { return nil }
            // realpath оставляет регистр, как он набран: на регистронезависимом томе — не как на диске.
            let values = try? URL(fileURLWithPath: real, isDirectory: true).resourceValues(forKeys: [.canonicalPathKey])
            return values?.canonicalPath ?? real
        }.value
    }

    public func isSameItem(atPath first: String, andPath second: String) async -> Bool {
        await Task.detached(priority: .userInitiated) { Self.isSameItem(first, second) }.value
    }

    public func copyItem(atPath source: String, toPath destination: String) async throws(FileOperationError) {
        // FileManager.copyItem отказывает, если назначение занято, и копирует ссылку как ссылку.
        try await run { try FileManager.default.copyItem(atPath: source, toPath: destination) }
    }

    public func moveItem(atPath source: String, toPath destination: String) async throws(FileOperationError) {
        try await run {
            // RENAME_EXCL: атомарно и без замены (rename заменил бы файл и пустой каталог).
            if renamex_np(source, destination, UInt32(RENAME_EXCL)) == 0 { return }
            let code = errno
            switch code {
            case EEXIST where Self.isSameItem(source, destination):
                // Смена только регистра имени на регистронезависимом томе.
                guard rename(source, destination) == 0 else { throw Self.posix(errno, destination) }
            case EXDEV, ENOTSUP:
                try FileManager.default.moveItem(atPath: source, toPath: destination)
            default:
                throw Self.posix(code, destination)
            }
        }
    }

    public func trashItem(atPath path: String) async throws(FileOperationError) {
        let trash = trash
        try await run { try trash(URL(fileURLWithPath: path)) }
    }

    private static func kind(_ path: String) -> FileItemKind? {
        var info = stat()
        guard lstat(path, &info) == 0 else { return nil }
        switch info.st_mode & S_IFMT {
        case S_IFLNK: return .symbolicLink
        case S_IFDIR: return .directory
        default: return .file
        }
    }

    /// Один inode и одно имя без учёта регистра в одном каталоге: жёсткие ссылки под разными
    /// именами — разные элементы.
    private static func isSameItem(_ first: String, _ second: String) -> Bool {
        var a = stat()
        var b = stat()
        guard lstat(first, &a) == 0, lstat(second, &b) == 0, a.st_dev == b.st_dev, a.st_ino == b.st_ino
        else { return false }
        let left = first as NSString
        let right = second as NSString
        return left.lastPathComponent.compare(right.lastPathComponent, options: .caseInsensitive) == .orderedSame
    }

    private static func posix(_ code: Int32, _ path: String) -> FileOperationError {
        FileOperationError(message: String(localized: "“\(path)”: \(String(cString: strerror(code)))", table: "Core", comment: "File operation error; path, then the system reason"))
    }

    private func run(_ work: @escaping @Sendable () throws -> Void) async throws(FileOperationError) {
        let result = await Task.detached(priority: .userInitiated) { () -> FileOperationError? in
            do {
                try work()
                return nil
            } catch let error as FileOperationError {
                return error
            } catch {
                return FileOperationError(message: (error as NSError).localizedDescription)
            }
        }.value
        if let result { throw result }
    }
}
