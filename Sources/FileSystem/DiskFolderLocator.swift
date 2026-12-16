import Core
import Darwin
import Foundation

/// Папка проекта без git на диске (порт `FolderLocator`): путь с разрешёнными симлинками.
public struct DiskFolderLocator: FolderLocator {
    public init() {}

    public func folder(at path: String) async -> ProjectLocation? {
        await Task.detached(priority: .userInitiated) { () -> ProjectLocation? in
            // realpath, а не resolvingSymlinksInPath: тот срезает `/private`, а FSEvents и git
            // сообщают пути с ним.
            guard let resolved = realpath(path, nil) else { return nil }
            defer { free(resolved) }
            let real = String(cString: resolved)
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: real, isDirectory: &isDirectory), isDirectory.boolValue,
                FileManager.default.isReadableFile(atPath: real)
            else { return nil }
            return ProjectLocation(path: real)
        }.value
    }
}
