/// Узел дерева проекта: файл или каталог рабочего дерева.
///
/// Узел — ссылочный объект: при перечитывании каталога уцелевшие элементы остаются теми же
/// объектами, поэтому представление сохраняет раскрытие и выделение.
@MainActor
public final class ProjectTreeNode {
    /// Путь относительно корня репозитория; у корня — пустой.
    public let path: RepoPath
    public let name: String
    public let isDirectory: Bool
    /// Символическая ссылка.
    public let isSymbolicLink: Bool
    /// Игнорируется правилами VCS (.gitignore и др.).
    public internal(set) var isIgnored: Bool
    public private(set) weak var parent: ProjectTreeNode?
    /// Все элементы каталога, включая игнорируемые; `nil` — ещё не загружены.
    var loadedChildren: [ProjectTreeNode]?

    init(
        path: RepoPath, name: String, isDirectory: Bool, isSymbolicLink: Bool = false, isIgnored: Bool,
        parent: ProjectTreeNode?
    ) {
        self.path = path
        self.name = name
        self.isDirectory = isDirectory
        self.isSymbolicLink = isSymbolicLink
        self.isIgnored = isIgnored
        self.parent = parent
    }

    public var isRoot: Bool { parent == nil }
    /// Содержимое каталога уже прочитано.
    public var isLoaded: Bool { loadedChildren != nil }

    /// Узел — символическая ссылка или лежит за ней: VCS туда не заходит.
    var isBeyondSymbolicLink: Bool {
        var node: ProjectTreeNode? = self
        while let current = node {
            if current.isSymbolicLink { return true }
            node = current.parent
        }
        return false
    }

    /// Путь дочернего элемента с именем `name`.
    func childPath(_ name: String) -> RepoPath {
        path.rawValue.isEmpty ? RepoPath(name) : RepoPath(path.rawValue + "/" + name)
    }
}

/// Результат `ProjectTree.reveal`: что выбрать и какие каталоги раскрыть (корень первым).
@MainActor
public struct ProjectTreeReveal {
    /// Выбираемый узел: сам путь либо его ближайший существующий предок.
    public let node: ProjectTreeNode
    /// Каталоги, которые надо раскрыть, от корня вглубь.
    public let expand: [ProjectTreeNode]
    /// `false` — самого пути в дереве нет, выбран предок.
    public let isExact: Bool
}

/// Дерево файлов открытого проекта с ленивой загрузкой.
///
/// Каталог читается только при раскрытии (`load`), поэтому большой репозиторий открывается
/// за время чтения одного корневого каталога, а память растёт только с раскрытыми каталогами.
/// Служебный каталог VCS (`.git`) скрыт на любом уровне. Игнорируемые файлы помечаются
/// (одна проверка правил на загрузку каталога; содержимое игнорируемого каталога игнорируется
/// целиком без проверки) и по `showIgnored` скрываются.
///
/// Изменения на диске приходят от наблюдателя (`apply`): перечитываются только уже
/// загруженные каталоги, затронутые изменением.
@MainActor
public final class ProjectTree {
    /// Имя служебного каталога VCS, скрываемого в дереве.
    public static let metadataDirectoryName = ".git"

    public let root: RepositoryRoot
    public let rootNode: ProjectTreeNode
    /// Показывать игнорируемые файлы и каталоги.
    public var showIgnored: Bool

    private let listing: any DirectoryListing
    private let ignore: any IgnoreChecking
    /// Последнее чтение каждого каталога: следующее начинается после предыдущего.
    private var reads: [ObjectIdentifier: Task<Bool, Never>] = [:]

    public init(root: RepositoryRoot, listing: any DirectoryListing, ignore: any IgnoreChecking, showIgnored: Bool = true) {
        self.root = root
        self.listing = listing
        self.ignore = ignore
        self.showIgnored = showIgnored
        rootNode = ProjectTreeNode(path: RepoPath(""), name: root.name, isDirectory: true, isIgnored: false, parent: nil)
    }

    /// Видимые элементы каталога в порядке показа; `nil` — каталог ещё не загружен.
    public func children(of node: ProjectTreeNode) -> [ProjectTreeNode]? {
        guard let all = node.loadedChildren else { return nil }
        return showIgnored ? all : all.filter { !$0.isIgnored }
    }

    /// Загрузить каталог, если он ещё не загружен. Возвращает `true`, если видимое
    /// содержимое изменилось.
    @discardableResult
    public func load(_ node: ProjectTreeNode) async -> Bool {
        guard node.isDirectory else { return false }
        if let running = reads[ObjectIdentifier(node)] {
            let changed = await running.value
            if node.isLoaded { return changed }
        }
        guard !node.isLoaded else { return false }
        return await reload(node)
    }

    /// Перечитать каталог с диска. Возвращает `true`, если видимое содержимое изменилось.
    @discardableResult
    public func reload(_ node: ProjectTreeNode) async -> Bool {
        guard node.isDirectory else { return false }
        let key = ObjectIdentifier(node)
        let previous = reads[key]
        let task = Task { @MainActor [weak self] () -> Bool in
            _ = await previous?.value
            guard let self else { return false }
            return await self.read(node)
        }
        reads[key] = task
        let changed = await task.value
        if reads[key] == task { reads[key] = nil }
        return changed
    }

    /// Учесть изменения с диска. Возвращает каталоги, видимое содержимое которых изменилось
    /// (их представление перечитывает), родители раньше детей.
    public func apply(_ change: WorkspaceChange) async -> [ProjectTreeNode] {
        // Пропущенные события и правка правил игнорирования затрагивают любые каталоги.
        if change.requiresRescan || change.paths.contains(where: { Self.isIgnoreRules($0) }) {
            return await refreshLoaded()
        }
        var targets: [ProjectTreeNode] = []
        var seen: Set<ObjectIdentifier> = []
        for path in change.paths {
            let isDirectory = path.rawValue.hasSuffix("/")
            var components = path.rawValue.split(separator: "/").map(String.init)
            guard !components.isEmpty else { continue }
            var candidates: [[String]] = []
            if isDirectory { candidates.append(components) }
            components.removeLast()
            candidates.append(components)
            for candidate in candidates {
                guard let node = loadedNode(at: candidate), seen.insert(ObjectIdentifier(node)).inserted else { continue }
                targets.append(node)
            }
        }
        return await reloadAll(targets)
    }

    /// Перечитать все загруженные каталоги (например, при возврате к окну: события
    /// игнорируемых путей наблюдатель не передаёт). Возвращает изменившиеся.
    public func refreshLoaded() async -> [ProjectTreeNode] {
        var loaded: [ProjectTreeNode] = []
        var queue = [rootNode]
        while !queue.isEmpty {
            let node = queue.removeFirst()
            guard let children = node.loadedChildren else { continue }
            loaded.append(node)
            queue.append(contentsOf: children.filter(\.isDirectory))
        }
        return await reloadAll(loaded)
    }

    /// Абсолютный путь узла на диске.
    public func absolutePath(of node: ProjectTreeNode) -> String {
        node.path.rawValue.isEmpty ? root.path : Self.join(root.path, node.path.rawValue)
    }

    /// Загруженный узел по пути относительно корня; `nil`, если путь не загружен.
    public func loadedNode(at path: RepoPath) -> ProjectTreeNode? {
        loadedNode(at: path.rawValue.split(separator: "/").map(String.init))
    }

    /// Найти в дереве узел для пути (Select Opened File): каталоги от корня загружаются по
    /// мере спуска. Нет самого пути (удалён, скрыт как игнорируемый, не существует) — ближайший
    /// существующий видимый предок. `nil` — путь пуст или выходит за репозиторий (`..`).
    public func reveal(_ path: RepoPath) async -> ProjectTreeReveal? {
        let components = path.rawValue.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        guard !components.isEmpty, !components.contains(".."), !components.contains(".") else { return nil }
        var node = rootNode
        var expand: [ProjectTreeNode] = []
        for name in components {
            await load(node)
            guard let next = children(of: node)?.first(where: { $0.name == name }) else { break }
            expand.append(node)
            node = next
        }
        // Предки раскрываются все; сам каталог-результат — нет (его только выбирают).
        return ProjectTreeReveal(node: node, expand: expand, isExact: node.path == path)
    }

    // MARK: - Внутреннее

    private func loadedNode(at components: [String]) -> ProjectTreeNode? {
        var node = rootNode
        for name in components {
            guard let next = node.loadedChildren?.first(where: { $0.name == name }), next.isDirectory else { return nil }
            node = next
        }
        return node.isLoaded ? node : nil
    }

    /// Перечитать каталоги по очереди, родителей раньше детей: игнорируемость наследуется.
    private func reloadAll(_ nodes: [ProjectTreeNode]) async -> [ProjectTreeNode] {
        let ordered = nodes.sorted { depth(of: $0) < depth(of: $1) }
        var changed: [ProjectTreeNode] = []
        for node in ordered where node.isLoaded && isAttached(node) {
            if await reload(node) { changed.append(node) }
        }
        return changed
    }

    private func depth(of node: ProjectTreeNode) -> Int {
        node.path.rawValue.isEmpty ? 0 : node.path.rawValue.split(separator: "/").count
    }

    /// Узел всё ещё в дереве (каталог не удалён при перечитывании родителя).
    private func isAttached(_ node: ProjectTreeNode) -> Bool {
        var current = node
        while let parent = current.parent {
            guard parent.loadedChildren?.contains(where: { $0 === current }) == true else { return false }
            current = parent
        }
        return current === rootNode
    }

    private func read(_ node: ProjectTreeNode) async -> Bool {
        let listed: [DirectoryEntry]
        do {
            listed = try await listing.entries(atPath: absolutePath(of: node))
        } catch {
            // Сбой чтения (нет прав, каталог подменяют) — прежнее содержимое остаётся.
            if node.isLoaded { return false }
            listed = []
        }
        let entries = listed.filter { $0.name != Self.metadataDirectoryName && $0.name != "." && $0.name != ".." }
        let ignored: Set<RepoPath>
        if node.isIgnored {
            ignored = Set(entries.map { node.childPath($0.name) })
        } else if entries.isEmpty || node.isBeyondSymbolicLink {
            // За символической ссылкой git правила не проверяет (pathspec beyond a symbolic link).
            ignored = []
        } else {
            // Каталог для правил — с `/` на конце: шаблоны вида `build/` подходят только к каталогам.
            // Ссылка на каталог — без `/`: git не идёт за ссылку и отверг бы весь запрос.
            let queries = entries.map {
                RepoPath(node.childPath($0.name).rawValue + ($0.isDirectory && !$0.isSymbolicLink ? "/" : ""))
            }
            let result = (try? await ignore.ignoredPaths(queries)) ?? []
            ignored = Set(result.map { RepoPath($0.rawValue.hasSuffix("/") ? String($0.rawValue.dropLast()) : $0.rawValue) })
        }

        let before = visibleSignature(node)
        var existing: [String: ProjectTreeNode] = [:]
        for child in node.loadedChildren ?? [] { existing[child.name] = child }
        var children: [ProjectTreeNode] = []
        children.reserveCapacity(entries.count)
        for entry in entries {
            let path = node.childPath(entry.name)
            let isIgnored = ignored.contains(path)
            if let child = existing[entry.name], child.isDirectory == entry.isDirectory,
               child.isSymbolicLink == entry.isSymbolicLink {
                child.isIgnored = isIgnored
                children.append(child)
            } else {
                children.append(ProjectTreeNode(
                    path: path, name: entry.name, isDirectory: entry.isDirectory,
                    isSymbolicLink: entry.isSymbolicLink, isIgnored: isIgnored, parent: node))
            }
        }
        children.sort(by: Self.precedes)
        node.loadedChildren = children
        return before != visibleSignature(node)
    }

    private struct Signature: Equatable {
        var loaded: Bool
        var items: [ObjectIdentifier]
        var ignored: [Bool]
    }

    private func visibleSignature(_ node: ProjectTreeNode) -> Signature {
        let children = self.children(of: node) ?? []
        return Signature(loaded: node.isLoaded, items: children.map(ObjectIdentifier.init), ignored: children.map(\.isIgnored))
    }

    /// Каталоги раньше файлов, затем по имени без учёта регистра.
    static func precedes(_ lhs: ProjectTreeNode, _ rhs: ProjectTreeNode) -> Bool {
        if lhs.isDirectory != rhs.isDirectory { return lhs.isDirectory }
        let left = lhs.name.lowercased(), right = rhs.name.lowercased()
        return left == right ? lhs.name < rhs.name : left < right
    }

    private static func isIgnoreRules(_ path: RepoPath) -> Bool {
        path.fileName == ".gitignore"
    }

    private static func join(_ base: String, _ relative: String) -> String {
        base.hasSuffix("/") ? base + relative : base + "/" + relative
    }
}
