/// Дерево каталогов из путей файлов — общее для дерева изменений панели коммита и списка файлов
/// коммита в Git log. Цепочки каталогов с единственным подкаталогом сжимаются (`Sources/Core`),
/// каталоги идут перед файлами, внутри — по имени без учёта регистра.
public enum PathTree {
    public struct Directory<Leaf: Sendable>: Sendable {
        /// Полный путь каталога от корня репозитория.
        public var path: String
        /// Подпись: имя каталога или сжатая цепочка `a/b/c`.
        public var title: String
        public var children: [Node<Leaf>]
    }

    public indirect enum Node<Leaf: Sendable>: Sendable {
        case directory(Directory<Leaf>)
        /// Файл: имя в каталоге и исходный лист.
        case file(name: String, leaf: Leaf)
    }

    /// Узлы верхнего уровня для листьев `leaves`; положение листа задаёт `path`.
    public static func build<Leaf: Sendable>(_ leaves: [Leaf], path: (Leaf) -> RepoPath) -> [Node<Leaf>] {
        let root = Folder<Leaf>()
        for leaf in leaves {
            let rawPath = path(leaf).rawValue
            let components = rawPath.split(separator: "/").map(String.init)
            root.insert(leaf, components: components[...], fallbackName: rawPath)
        }
        return root.nodes(parentPath: "")
    }

    static func precedes(_ lhs: String, _ rhs: String) -> Bool {
        let (left, right) = (lhs.lowercased(), rhs.lowercased())
        return left == right ? lhs < rhs : left < right
    }

    /// Каталог при построении (ссылочный тип: проще вставлять по пути).
    private final class Folder<Leaf: Sendable> {
        var folders: [String: Folder] = [:]
        var files: [(name: String, leaf: Leaf)] = []

        func insert(_ leaf: Leaf, components: ArraySlice<String>, fallbackName: String) {
            guard components.count > 1, let head = components.first else {
                files.append((components.first ?? fallbackName, leaf))
                return
            }
            let child = folders[head] ?? Folder()
            folders[head] = child
            child.insert(leaf, components: components.dropFirst(), fallbackName: fallbackName)
        }

        func nodes(parentPath: String) -> [Node<Leaf>] {
            let directories = folders.keys.sorted(by: PathTree.precedes).map { name -> Node<Leaf> in
                // Сжатие: каталог без файлов с единственным подкаталогом сливается с ним.
                var title = name
                var folder = folders[name]!
                while folder.files.isEmpty, folder.folders.count == 1, let (next, inner) = folder.folders.first {
                    title += "/" + next
                    folder = inner
                }
                let path = parentPath.isEmpty ? title : parentPath + "/" + title
                return .directory(Directory(path: path, title: title, children: folder.nodes(parentPath: path)))
            }
            let fileNodes = files.sorted { PathTree.precedes($0.name, $1.name) }.map {
                Node<Leaf>.file(name: $0.name, leaf: $0.leaf)
            }
            return directories + fileNodes
        }
    }
}
