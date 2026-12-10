/// Список недавних проектов: самый свежий первым, без повторов, не длиннее `limit`.
public struct RecentProjects: Equatable, Sendable {
    public static let defaultLimit = 20

    public private(set) var items: [ProjectLocation]
    public let limit: Int

    public init(_ items: [ProjectLocation] = [], limit: Int = RecentProjects.defaultLimit) {
        self.limit = max(1, limit)
        self.items = []
        // Порядок из хранилища сохраняется; дубликаты и хвост сверх лимита отбрасываются.
        for item in items where !self.items.contains(item) && self.items.count < self.limit {
            self.items.append(item)
        }
    }

    /// Проект открыт: поднимается в начало списка.
    public mutating func touch(_ project: ProjectLocation) {
        items.removeAll { $0 == project }
        items.insert(project, at: 0)
        if items.count > limit {
            items.removeLast(items.count - limit)
        }
    }

    public mutating func remove(_ project: ProjectLocation) {
        items.removeAll { $0 == project }
    }
}
