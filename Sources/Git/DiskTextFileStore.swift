import Core
import Foundation

/// Файлы рабочего дерева для редактора (порт `TextFileAccess`): чтение с лимитом размера и
/// атомарная запись с сохранением прав и атрибутов файла. Операции — вне главного потока.
///
/// Лежит в модуле Git временно: модуль файловой системы появится с задачей FSEvents.
public struct DiskTextFileStore: TextFileAccess {
    public let root: RepositoryRoot

    public init(root: RepositoryRoot) {
        self.root = root
    }

    public func read(_ path: RepoPath, maxBytes: Int) async throws(EditorFileError) -> FileReadResult {
        let url = try resolve(path)
        return try await run { () throws(EditorFileError) -> FileReadResult in
            let values: URLResourceValues
            do {
                values = try url.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey])
            } catch {
                throw Self.map(error, path: path)
            }
            if values.isDirectory == true {
                throw EditorFileError(kind: .isDirectory, message: String(localized: "“\(path.rawValue)” is a folder", table: "Core", comment: "Editor error; %@ is the path"))
            }
            if let size = values.fileSize, size > maxBytes {
                return .tooLarge(size: size)
            }
            do {
                // Без отображения в память: файл могут обрезать снаружи во время чтения (SIGBUS).
                return .content(Array(try Data(contentsOf: url, options: [])))
            } catch {
                throw Self.map(error, path: path)
            }
        }
    }

    public func readResource(_ path: RepoPath, maxBytes: Int) async throws(EditorFileError) -> FileReadResult {
        // Ссылки разрешаются до проверки границы и размера: у самой ссылки размер — длина пути.
        let target = try resolve(path).resolvingSymlinksInPath()
        let rootPath = URL(fileURLWithPath: root.path, isDirectory: true).resolvingSymlinksInPath().path
        guard target.path.hasPrefix(rootPath + "/") else {
            throw EditorFileError(kind: .other, message: String(localized: "“\(path.rawValue)” points outside the working tree", table: "Core", comment: "Editor error; %@ is the path"))
        }
        return try await run { () throws(EditorFileError) -> FileReadResult in
            do {
                let values = try target.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
                guard values.isRegularFile == true else {
                    throw EditorFileError(kind: .other, message: String(localized: "“\(path.rawValue)” is not a regular file", table: "Core", comment: "Editor error; %@ is the path"))
                }
                if let size = values.fileSize, size > maxBytes { return .tooLarge(size: size) }
                return .content(Array(try Data(contentsOf: target, options: [])))
            } catch let error as EditorFileError {
                throw error
            } catch {
                throw Self.map(error, path: path)
            }
        }
    }

    public func write(_ bytes: [UInt8], to path: RepoPath) async throws(EditorFileError) {
        // Запись по ссылке меняет файл, на который она указывает, а не саму ссылку.
        let url = try resolve(path).resolvingSymlinksInPath()
        try await run { () throws(EditorFileError) in
            let manager = FileManager.default
            let directory = url.deletingLastPathComponent()
            let temporary = directory.appendingPathComponent(".\(url.lastPathComponent).mpide-\(UUID().uuidString)")
            do {
                try Data(bytes).write(to: temporary, options: [])
                if manager.fileExists(atPath: url.path) {
                    // replaceItemAt переносит права, владельца и атрибуты исходного файла.
                    _ = try manager.replaceItemAt(url, withItemAt: temporary)
                } else {
                    try manager.moveItem(at: temporary, to: url)
                }
            } catch {
                try? manager.removeItem(at: temporary)
                throw Self.map(error, path: path)
            }
        }
    }

    /// Абсолютный путь внутри корня; путь, уводящий из рабочего дерева (`..`), — ошибка.
    private func resolve(_ path: RepoPath) throws(EditorFileError) -> URL {
        let rootURL = URL(fileURLWithPath: root.path, isDirectory: true).standardizedFileURL
        let url = rootURL.appendingPathComponent(path.rawValue).standardizedFileURL
        guard !path.rawValue.isEmpty, url.path.hasPrefix(rootURL.path + "/") else {
            throw EditorFileError(kind: .other, message: String(localized: "“\(path.rawValue)” is outside the working tree", table: "Core", comment: "Editor error; %@ is the path"))
        }
        return url
    }

    private func run<T: Sendable>(
        _ work: @escaping @Sendable () throws(EditorFileError) -> T
    ) async throws(EditorFileError) -> T {
        let result = await Task.detached(priority: .userInitiated) { () -> Result<T, EditorFileError> in
            do throws(EditorFileError) { return .success(try work()) } catch { return .failure(error) }
        }.value
        return try result.get()
    }

    private static func map(_ error: any Error, path: RepoPath) -> EditorFileError {
        let nsError = error as NSError
        let kind: EditorFileError.Kind
        switch (nsError.domain, nsError.code) {
        case (NSCocoaErrorDomain, NSFileReadNoSuchFileError), (NSCocoaErrorDomain, NSFileNoSuchFileError),
            (NSPOSIXErrorDomain, Int(ENOENT)):
            kind = .notFound
        case (NSCocoaErrorDomain, NSFileReadNoPermissionError), (NSCocoaErrorDomain, NSFileWriteNoPermissionError),
            (NSPOSIXErrorDomain, Int(EACCES)), (NSPOSIXErrorDomain, Int(EPERM)):
            kind = .permissionDenied
        default:
            kind = .other
        }
        return EditorFileError(kind: kind, message: String(localized: "“\(path.rawValue)”: \(nsError.localizedDescription)", table: "Core", comment: "Editor error; path, then the system reason"))
    }
}
