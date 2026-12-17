import Foundation

/// Правила файловых операций дерева проекта: имена, выделение, пути относительно корня.
public enum FileOperationRules {
    /// Почему `name` не годится в имя файла или каталога; `nil` — годится.
    public static func nameError(_ name: String) -> String? {
        if name.isEmpty { return String(localized: "Name cannot be empty", table: "Core", comment: "File name validation") }
        if name == "." || name == ".." { return String(localized: "“\(name)” is not a valid name", table: "Core", comment: "File name validation; %@ is the typed name") }
        if name.contains("/") || name.contains("\0") { return String(localized: "Name cannot contain “/”", table: "Core", comment: "File name validation") }
        return nil
    }

    /// Выделение без повторов и без путей, лежащих внутри другого выбранного каталога;
    /// порядок оставшихся сохраняется.
    public static func normalized(_ paths: [RepoPath]) -> [RepoPath] {
        normalized(paths.map(\.rawValue)).map { RepoPath($0) }
    }

    static func normalized(_ paths: [String]) -> [String] {
        let all = Set(paths)
        var seen: Set<String> = []
        return paths.filter { path in
            guard seen.insert(path).inserted else { return false }
            return !all.contains { other in other != path && isInside(path, other) }
        }
    }

    /// `path` лежит строго внутри каталога `directory` (оба — в одной записи путей).
    static func isInside(_ path: String, _ directory: String) -> Bool {
        if directory.isEmpty { return !path.isEmpty }
        return path.hasPrefix(directory.hasSuffix("/") ? directory : directory + "/")
    }

    /// `number`-е имя копии в стиле Finder: «name copy.ext», «name copy 2.ext»… Имя, которое
    /// уже само копия, нумеруется от исходного. У каталога и dotfile расширения нет.
    public static func copyName(for name: String, isDirectory: Bool, number: Int) -> String {
        var stem = name
        var suffix = ""
        if !isDirectory, let dot = name.lastIndex(of: "."), dot != name.startIndex {
            stem = String(name[..<dot])
            suffix = String(name[dot...])
        }
        if let range = stem.firstMatch(of: /\ copy(\ [0-9]+)?$/)?.range, range.lowerBound != stem.startIndex {
            stem.removeSubrange(range)
        }
        return stem + (number == 1 ? " copy" : " copy \(number)") + suffix
    }

    /// Путь элемента `name` в каталоге `directory` (пустой каталог — корень проекта).
    public static func child(of directory: RepoPath, named name: String) -> RepoPath {
        directory.rawValue.isEmpty ? RepoPath(name) : RepoPath(directory.rawValue + "/" + name)
    }

    /// Каталог, в котором лежит `path`; у элемента корня — пустой путь.
    public static func parent(of path: RepoPath) -> RepoPath {
        guard let slash = path.rawValue.lastIndex(of: "/") else { return RepoPath("") }
        return RepoPath(String(path.rawValue[..<slash]))
    }

    /// Каталог, набранный в диалоге: путь от корня проекта (пусто или «.» — корень) либо
    /// абсолютный путь внутри него. `nil` — путь выходит за проект.
    public static func directory(typed: String, root: RepositoryRoot) -> RepoPath? {
        var text = String(typed.drop { $0.isWhitespace })
        while text.last?.isWhitespace == true { text.removeLast() }
        var rootPath = root.path
        while rootPath.count > 1, rootPath.hasSuffix("/") { rootPath.removeLast() }
        if text.hasPrefix("/") {
            if text == rootPath { return RepoPath("") }
            guard isInside(text, rootPath) else { return nil }
            text.removeFirst(rootPath.count)
        } else if text.hasPrefix("~") {
            return nil
        }
        let components = text.split(separator: "/").filter { $0 != "." }
        guard !components.contains("..") else { return nil }
        return RepoPath(components.joined(separator: "/"))
    }
}
