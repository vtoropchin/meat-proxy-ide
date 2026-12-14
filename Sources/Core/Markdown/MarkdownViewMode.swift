import Observation

/// Режим вкладки Markdown-файла, как в JetBrains.
public enum MarkdownViewMode: String, CaseIterable, Sendable {
    case source
    case split
    case preview

    public var showsSource: Bool { self != .preview }
    public var showsPreview: Bool { self != .source }
}

/// Файлы, у вкладок которых есть режимы просмотра.
public enum MarkdownFile {
    private static let extensions: Set<String> = ["md", "markdown", "mdown", "mkd"]

    public static func matches(_ path: RepoPath) -> Bool {
        let name = path.fileName
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return false }
        return extensions.contains(name[name.index(after: dot)...].lowercased())
    }
}

/// Хранилище выбранного режима (реализация — Main).
@MainActor
public protocol MarkdownViewModeStore {
    func loadMode() -> MarkdownViewMode?
    func saveMode(_ mode: MarkdownViewMode)
}

/// Режим один на всё приложение: выбор применяется ко всем Markdown-вкладкам всех окон,
/// новые вкладки открываются в нём, и он переживает перезапуск.
@MainActor
@Observable
public final class MarkdownViewModeModel {
    public private(set) var mode: MarkdownViewMode
    @ObservationIgnored private let store: (any MarkdownViewModeStore)?

    /// `store == nil` — выбор живёт только в памяти.
    public init(store: (any MarkdownViewModeStore)? = nil) {
        self.store = store
        mode = store?.loadMode() ?? .split
    }

    public func select(_ mode: MarkdownViewMode) {
        guard self.mode != mode else { return }
        self.mode = mode
        store?.saveMode(mode)
    }
}
