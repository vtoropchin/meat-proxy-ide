import Foundation

/// Проекты попапа кнопки проекта в заголовке окна: секции открытых и недавних.
/// Чистая модель; действия, поиск и выбор — `ProjectSwitcher`, рисование — в UI.
public enum ProjectMenu {
    public struct Item: Equatable, Sendable {
        public let project: ProjectLocation
        public let name: String
        /// Путь проекта; домашний каталог заменён на `~`.
        public let displayPath: String
        /// Проект окна, из которого открыт попап.
        public let isCurrent: Bool
    }

    public struct Section: Equatable, Sendable {
        public enum Kind: Equatable, Sendable {
            case open, recent
        }

        public let kind: Kind
        public let items: [Item]

        public var title: String {
            switch kind {
            case .open: String(localized: "Open Projects", table: "Core", comment: "Project menu section title")
            case .recent: String(localized: "Recent Projects", table: "Core", comment: "Project menu section title")
            }
        }
    }

    /// Открытые проекты в переданном порядке, затем недавние без открытых в их порядке.
    /// Секция без строк не входит в результат.
    public static func sections(
        current: ProjectLocation, open: [ProjectLocation], recent: [ProjectLocation], homeDirectory: String
    ) -> [Section] {
        func items(_ projects: [ProjectLocation]) -> [Item] {
            projects.map {
                Item(
                    project: $0, name: $0.name, displayPath: abbreviate($0.path, homeDirectory: homeDirectory),
                    isCurrent: $0 == current)
            }
        }
        let openSet = Set(open)
        return [
            Section(kind: .open, items: items(open)),
            Section(kind: .recent, items: items(recent.filter { !openSet.contains($0) })),
        ].filter { !$0.items.isEmpty }
    }

    static func abbreviate(_ path: String, homeDirectory: String) -> String {
        guard !homeDirectory.isEmpty else { return path }
        if path == homeDirectory { return "~" }
        guard path.hasPrefix(homeDirectory + "/") else { return path }
        return "~" + path.dropFirst(homeDirectory.count)
    }
}
