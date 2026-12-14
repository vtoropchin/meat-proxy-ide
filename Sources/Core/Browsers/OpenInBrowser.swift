/// «Открыть в браузере»: сначала правки вкладки записываются на диск, затем браузер открывает
/// файл. Не записались — браузер не открывается.
@MainActor
public struct OpenInBrowser {
    public enum Failure: Error, Equatable, Sendable {
        /// Файл изменён на диске, а во вкладке есть правки: решение за пользователем (баннер),
        /// запись затёрла бы чужую версию.
        case changedOnDisk(RepoPath)
        /// Правки не записались; второе значение — причина.
        case notSaved(RepoPath, String)
        case openFailed(RepoPath, String)
    }

    private let browsers: any WebBrowserOpening

    public init(browsers: any WebBrowserOpening) {
        self.browsers = browsers
    }

    /// Установленные браузеры в порядке показа.
    public var installedBrowsers: [WebBrowser] {
        WebBrowser.ordered(browsers.installedBrowsers())
    }

    /// - Parameters:
    ///   - browser: `nil` — браузер по умолчанию.
    ///   - isBlocked: путь нельзя записывать без решения пользователя (конфликт с диском).
    /// - Returns: `nil`, если файл открыт.
    public func callAsFunction(
        _ path: RepoPath, in browser: WebBrowser?, root: RepositoryRoot, editor: EditorSession,
        isBlocked: @MainActor (RepoPath) -> Bool = { _ in false }
    ) async -> Failure? {
        if let document = editor.document(for: path), document.hasUnsavedChanges || document.isSaving {
            if isBlocked(path) { return .changedOnDisk(path) }
            if await !editor.saveIfModified(path) {
                return .notSaved(path, document.saveError?.message ?? "")
            }
        }
        do {
            try await browsers.open(fileAtPath: root.path + "/" + path.rawValue, in: browser)
        } catch {
            return .openFailed(path, error.message)
        }
        return nil
    }
}
