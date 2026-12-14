/// Файлы, которые можно открыть в браузере.
public enum HTMLFile {
    private static let extensions: Set<String> = ["html", "htm", "xhtml"]

    public static func matches(_ path: RepoPath) -> Bool {
        let name = path.fileName
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return false }
        return extensions.contains(name[name.index(after: dot)...].lowercased())
    }
}
