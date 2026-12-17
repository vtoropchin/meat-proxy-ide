import Foundation

/// Строка списка попапа веток: папка (`feat/`) или ветка; `depth` — уровень вложенности.
public struct BranchTreeRow: Equatable, Sendable, Identifiable {
    public enum Content: Equatable, Sendable {
        case folder(isExpanded: Bool)
        case branch(BranchEntry)
    }

    /// Папка — `folder:local:feat/api` или `folder:remote:origin/feat`, ветка — `BranchEntry.id`.
    public let id: String
    /// Подпись: последний сегмент имени; у текущей ветки — полное имя.
    public let title: String
    public let depth: Int
    /// `id` папки, в которой лежит строка; `nil` — верхний уровень секции.
    public let parentID: String?
    public let content: Content

    public var isFolder: Bool {
        if case .folder = content { true } else { false }
    }

    public var isExpanded: Bool {
        if case .folder(true) = content { true } else { false }
    }

    public var entry: BranchEntry? {
        if case .branch(let entry) = content { entry } else { nil }
    }
}

/// Секция попапа веток («Local», «Remote») с видимыми строками дерева: имена с `/` разложены
/// по папкам, внутри уровня сначала папки, затем ветки, по имени без учёта регистра. Текущая
/// ветка — первая строка Local с полным именем и в дерево не входит.
public struct BranchTreeSection: Equatable, Sendable {
    public let title: String
    public let rows: [BranchTreeRow]

    /// Секции для веток `refs` с фильтром; пустые секции не возвращаются.
    /// `expansion` — выбор пользователя по `id` папки; без него развёрнуты только предки текущей
    /// ветки. При непустом фильтре все папки развёрнуты (пустых папок нет: ветки уже отобраны).
    public static func sections(refs: [Ref], filter: String, expansion: [String: Bool]) -> [BranchTreeSection] {
        let list = BranchList(refs: refs, filter: filter)
        let forced = !BranchList.needle(filter).isEmpty
        let currentName = BranchList(refs: refs).local.first(where: \.isCurrent)?.name
        var ancestors: Set<String> = []
        if let currentName {
            var path = ""
            for component in currentName.split(separator: "/").dropLast() {
                path = path.isEmpty ? String(component) : "\(path)/\(component)"
                ancestors.insert(folderID(scope: "local", path: path))
            }
        }
        func isExpanded(_ id: String) -> Bool {
            forced || (expansion[id] ?? ancestors.contains(id))
        }

        var local: [BranchTreeRow] = list.local.filter(\.isCurrent).map {
            BranchTreeRow(id: $0.id, title: $0.name, depth: 0, parentID: nil, content: .branch($0))
        }
        let localTree = Folder()
        for entry in list.local where !entry.isCurrent {
            localTree.insert(entry, components: entry.name.split(separator: "/").map(String.init)[...])
        }
        local += localTree.rows(scope: "local", isExpanded: isExpanded)

        let remoteTree = Folder()
        for entry in list.remote {
            guard case .remote(let remote) = entry.kind else { continue }
            remoteTree.insert(entry, components: ([remote] + entry.localName.split(separator: "/").map(String.init))[...])
        }
        return [
            BranchTreeSection(title: String(localized: "Local", table: "Core", comment: "Branches popup section: local branches"), rows: local),
            BranchTreeSection(title: String(localized: "Remote", table: "Core", comment: "Branches popup section: remote branches"), rows: remoteTree.rows(scope: "remote", isExpanded: isExpanded)),
        ].filter { !$0.rows.isEmpty }
    }

    static func folderID(scope: String, path: String) -> String { "folder:\(scope):\(path)" }

    /// Папка при построении (ссылочный тип: проще вставлять по пути). Цепочки не сжимаются,
    /// в отличие от `PathTree`: каждый сегмент имени ветки — отдельный уровень.
    private final class Folder {
        var folders: [String: Folder] = [:]
        var branches: [(name: String, entry: BranchEntry)] = []

        func insert(_ entry: BranchEntry, components: ArraySlice<String>) {
            guard components.count > 1, let head = components.first else {
                branches.append((components.first ?? entry.name, entry))
                return
            }
            let child = folders[head] ?? Folder()
            folders[head] = child
            child.insert(entry, components: components.dropFirst())
        }

        func rows(
            scope: String, parentPath: String = "", parentID: String? = nil, depth: Int = 0,
            isExpanded: (String) -> Bool
        ) -> [BranchTreeRow] {
            var result: [BranchTreeRow] = []
            for name in folders.keys.sorted(by: { $0.branchOrderLess($1) }) {
                let path = parentPath.isEmpty ? name : "\(parentPath)/\(name)"
                let id = BranchTreeSection.folderID(scope: scope, path: path)
                let expanded = isExpanded(id)
                result.append(BranchTreeRow(
                    id: id, title: name, depth: depth, parentID: parentID, content: .folder(isExpanded: expanded)))
                if expanded, let child = folders[name] {
                    result += child.rows(
                        scope: scope, parentPath: path, parentID: id, depth: depth + 1, isExpanded: isExpanded)
                }
            }
            for branch in branches.sorted(by: { $0.name.branchOrderLess($1.name) }) {
                result.append(BranchTreeRow(
                    id: branch.entry.id, title: branch.name, depth: depth, parentID: parentID,
                    content: .branch(branch.entry)))
            }
            return result
        }
    }
}
