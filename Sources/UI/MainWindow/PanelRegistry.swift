import AppKit
import Core
import SwiftUI

/// Всё, что панель окна проекта получает при создании своего вью.
@MainActor
public final class ProjectContext {
    public let project: ProjectLocation
    /// Корень проекта: корень репозитория либо папка без git.
    public let root: RepositoryRoot
    /// Модель репозитория окна: status, ссылки, операции. Общая для всех панелей окна;
    /// `nil` — папка без git (панели git в таком окне не регистрируются).
    public let repository: Repository?
    /// Раскладка окна: панель может открыть другую панель (`layout.showPanel(.commit)`).
    public let layout: ProjectLayout
    /// Наблюдатель файлов окна (FSEvents): обновляет `repository` и сообщает изменённые пути
    /// (`watcher.changes()`); `nil`, если наблюдение не подключено.
    public let watcher: WorkspaceWatcher?
    /// Открытые в редакторе файлы и их сверка с диском; `nil` без наблюдения.
    public let openFiles: OpenFilesMonitor?
    /// Открыть файл в редакторе окна (дерево проекта, поиск, лог). По умолчанию —
    /// вкладка `editor`.
    public var openFile: @MainActor (RepoPath) -> Void = { _ in }
    /// Вывести окно проекта вперёд (дифф из окна Push, переход из диффа в файл); задаёт окно проекта.
    public var bringWindowToFront: @MainActor () -> Void = {}
    /// Показать дифф файла в центральной области: любой список изменённых файлов. По умолчанию —
    /// preview-вкладка `editor.showDiff`: одна на окно, следующий вызов заменяет её содержимое.
    public var openDiff: @MainActor (DiffTab) -> Void = { _ in }
    /// Переход F7 / ⇧F7 к соседнему файлу: соседей даёт список, из которого открыта вкладка; ставит
    /// панель или окно этого списка. `nil` — список показывает другой набор файлов. Локальные
    /// изменения в словаре не нужны: их список — `commitWorkflow`.
    var diffNavigations: [DiffTab.List: @MainActor (DiffTab) -> DiffFileNavigation?] = [:]
    /// Коммит окна: изменённые файлы, выбор файлов и строк, сообщение. Общий для панели коммита и
    /// вкладки диффа локальных изменений; `nil` — папка без git.
    public private(set) lazy var commitWorkflow: CommitWorkflow? = repository.map { repository in
        CommitWorkflow(
            repository: repository, historyStore: commitMessageHistory, fileListMode: commitFileListMode,
            saveOpenFiles: { [editor] in await editor.saveAllFailures() })
    }
    private let commitMessageHistory: any CommitMessageHistoryStore
    /// Ветки и синхронизация с remote: попап статус-бара и команды Push/Update Project.
    /// `nil` — папка без git.
    public private(set) lazy var branches: BranchesModel? = repository.map { BranchesModel(repository: $0) }
    /// Вкладки редактора: панели открывают файлы через `editor.open(path, at:)`.
    public let editor: EditorSession
    /// Режим Markdown-вкладок: один на приложение (Main), по умолчанию — свой у окна.
    public let markdownViewMode: MarkdownViewModeModel
    /// Схемы предпросмотра Markdown, общие для окон; `nil` — блоки mermaid показываются кодом.
    public let diagrams: DiagramLibrary?
    /// Режим списков изменённых файлов (дерево / плоский), общий для всех списков и окон.
    public let commitFileListMode: CommitFileListViewModeModel
    /// Настройки push (защищённые ветки, выбор тегов): общие для всех окон и Settings ▸ Git.
    public let pushSettings: PushSettingsModel
    /// «Открыть в браузере»: список установленных браузеров и «сохранить и открыть».
    public let browserOpening: OpenInBrowser
    /// Показать ошибку открытия в браузере; окно проекта показывает её своим листом.
    public var presentBrowserFailure: @MainActor (OpenInBrowser.Failure) -> Void = {
        BrowserFailureAlert.show($0, in: nil)
    }
    /// Показать PR/MR в приложении (после создания). По умолчанию — запомнить его в
    /// `pendingPullRequest` и открыть панель `.pullRequests` (если она есть); панель при
    /// создании забирает запомненный PR/MR и ставит свой обработчик.
    public var openPullRequest: @MainActor (PullRequest) -> Void = { _ in }
    /// PR/MR, открытый до создания панели списка PR/MR.
    public var pendingPullRequest: PullRequest?
    /// Индекс символов окна (Go to Declaration, Find Usages, Go to Symbol); `nil` — индекса нет,
    /// команды навигации недоступны. Создаёт Main (`ProjectWindowEnvironment.makeSymbolIndex`).
    public let symbols: SymbolIndex?
    /// Файловые операции дерева проекта (адаптер из Main); `nil` — команды операций недоступны.
    public let fileOperating: (any FileOperating)?
    /// Навигация по символам окна поверх `symbols`: переход, Usages, сообщения статус-бара.
    public private(set) lazy var symbolNavigation: SymbolNavigation? = symbols.map { index in
        SymbolNavigation(
            index: index,
            open: { [weak self] in self?.open($0) },
            showUsagesPanel: { [weak self] in self?.layout.showPanel(.usages) },
            sourceText: { [weak self] path in await self?.sourceText(of: path) })
    }
    /// Выбрать путь в дереве проекта (ставит вью дерева); `nil`, пока вью не создано.
    public var projectTreeReveal: (@MainActor (RepoPath) -> Void)?
    /// Путь, запрошенный до создания вью дерева: вью забирает его при создании.
    public var pendingTreeReveal: RepoPath?

    public init(
        project: ProjectLocation, repository: Repository?, layout: ProjectLayout,
        watcher: WorkspaceWatcher? = nil, openFiles: OpenFilesMonitor? = nil, editor: EditorSession? = nil,
        markdownViewMode: MarkdownViewModeModel? = nil, commitFileListMode: CommitFileListViewModeModel? = nil,
        webBrowsers: (any WebBrowserOpening)? = nil, pushSettings: PushSettingsModel? = nil,
        symbols: SymbolIndex? = nil, fileOperating: (any FileOperating)? = nil,
        commitMessageHistory: (any CommitMessageHistoryStore)? = nil, diagrams: DiagramLibrary? = nil
    ) {
        self.diagrams = diagrams
        self.commitMessageHistory = commitMessageHistory ?? InMemoryCommitMessageHistoryStore()
        self.project = project
        self.fileOperating = fileOperating
        self.symbols = symbols
        self.repository = repository
        root = repository?.root ?? RepositoryRoot(path: project.path)
        self.layout = layout
        self.watcher = watcher
        self.openFiles = openFiles
        self.markdownViewMode = markdownViewMode ?? MarkdownViewModeModel()
        self.commitFileListMode = commitFileListMode ?? CommitFileListViewModeModel()
        self.pushSettings = pushSettings ?? PushSettingsModel()
        browserOpening = OpenInBrowser(browsers: webBrowsers ?? UnavailableWebBrowsers())
        let editor = editor ?? EditorSession(files: UnavailableTextFiles(), baseline: repository?.reader)
        self.editor = editor
        // Редактор сообщает монитору об открытых файлах; указания монитора применяет окно.
        if let openFiles { editor.connect(to: openFiles) }
        openFile = { path in Task { await editor.open(path) } }
        openDiff = { tab in editor.showDiff(tab) }
        openPullRequest = { [weak self] pullRequest in
            self?.pendingPullRequest = pullRequest
            self?.layout.showPanel(.pullRequests)
        }
    }
}

extension ProjectContext {
    /// Соседи F7 / ⇧F7 вкладки диффа даёт список, из которого она открыта.
    func diffNavigation(for tab: DiffTab) -> DiffFileNavigation? {
        guard tab.list == .localChanges else { return diffNavigations[tab.list]?(tab) }
        guard let files = commitWorkflow?.files else { return nil }
        return DiffFileNavigation(
            neighbor: { files.neighbor(of: tab.path, direction: $0) },
            open: { [weak self] next in
                files.selectFile(next)
                self?.openDiff(.localChanges(next))
            })
    }

    /// Show Diff (⌘D): локальные изменения файла во вкладке диффа с фокусом в ней; файл выделяется в
    /// списке панели коммита. `false` — у файла нет изменений или он в конфликте.
    @discardableResult
    func showLocalDiff(_ path: RepoPath) -> Bool {
        guard let commitWorkflow, commitWorkflow.hasLocalDiff(path) else { return false }
        commitWorkflow.sync()
        commitWorkflow.files.selectFile(path)
        openDiff(.localChanges(path))
        editor.requestDiffFocus()
        return true
    }

    func hasLocalDiff(_ path: RepoPath) -> Bool { commitWorkflow?.hasLocalDiff(path) == true }

    /// Путь для Select Opened File: файл выбранной вкладки (файл или дифф коммита); `nil` —
    /// вкладок нет или панели Project в окне нет.
    public var selectOpenedFilePath: RepoPath? {
        layout.zone(of: .project) == nil ? nil : editor.selectedFilePath
    }

    /// Select Opened File (⌥F1): показать панель Project, раскрыть предков файла выбранной
    /// вкладки, выбрать строку и отдать фокус дереву. Нет пути — сигнал и ничего больше.
    public func selectOpenedFile() {
        guard let path = selectOpenedFilePath else {
            NSSound.beep()
            return
        }
        selectInProjectView(path)
    }

    /// Показать панель Project и выбрать в ней `path` (ближайшего существующего предка, если
    /// самого пути в дереве нет).
    public func selectInProjectView(_ path: RepoPath) {
        layout.showPanel(.project)
        if let projectTreeReveal {
            projectTreeReveal(path)
        } else {
            pendingTreeReveal = path
        }
    }
}

extension ProjectContext {
    /// Открыть определение или использование символа: вкладка на его строке и колонке, окно проекта
    /// выходит вперёд.
    public func open(_ occurrence: SymbolOccurrence) {
        bringWindowToFront()
        Task { [editor] in await editor.open(occurrence.path, at: occurrence.position) }
    }

    /// Текст файла для навигации: буфер открытой вкладки (с несохранёнными правками), иначе диск
    /// (до 1 МБ, UTF-8); `nil` — не читается.
    func sourceText(of path: RepoPath) async -> String? {
        if let text = editor.document(for: path)?.textSource?() { return text }
        guard let bytes = await editor.fileBytes(path, maxBytes: SymbolIndex.maxFileBytes) else { return nil }
        return String(decoding: bytes, as: UTF8.self)
    }

    /// Открыть файл в постоянной вкладке на строке (1-based): окно проекта выходит вперёд, фокус —
    /// в редакторе, строка прокручена в видимую область. Недоступный файл — `editor.openFailure`.
    public func openFile(_ path: RepoPath, line: Int) {
        bringWindowToFront()
        Task { [editor] in await editor.open(path, at: TextPosition(line: line)) }
    }

    /// Открыть файлы в браузере (`nil` — браузер по умолчанию): сначала их правки
    /// сохраняются; ошибки показываются по одной на файл.
    @discardableResult
    public func openInBrowser(_ paths: [RepoPath], in browser: WebBrowser?) -> Task<Void, Never> {
        Task {
            for path in paths {
                let failure = await browserOpening(
                    path, in: browser, root: root, editor: editor,
                    isBlocked: { [weak openFiles] path in openFiles?.isAwaitingResolution(path) ?? false })
                if let failure { presentBrowserFailure(failure) }
            }
        }
    }
}

/// Регистрация панели (tool window) в фиксированной зоне окна проекта.
public struct PanelDescriptor: Identifiable {
    public let id: PanelID
    /// Заголовок в шапке зоны и подсказка кнопки на полосе инструментов.
    public let title: String
    public let zone: PanelZone
    /// Порядок кнопок в зоне: меньше — выше (левее). Стандартные панели — шагом 100.
    public let order: Int
    /// Иконка кнопки на полосе инструментов: SF Symbol или Octicon.
    public let icon: PanelIcon
    /// Создаёт вью панели. Вызывается один раз на окно, при первом показе панели;
    /// вью живёт, пока открыто окно, и сохраняет своё состояние при переключении панелей.
    public let makeView: @MainActor (ProjectContext) -> NSView
    /// Панели нужен git-репозиторий: в окне папки без git её нет (`PanelRegistry.available`).
    public var requiresRepository = false
    /// Кнопки в шапке зоны, пока панель открыта (слева от «спрятать зону»).
    public var headerActions: [PanelHeaderAction] = []

    public init(
        id: PanelID, title: String, zone: PanelZone, order: Int, icon: PanelIcon,
        makeView: @escaping @MainActor (ProjectContext) -> NSView
    ) {
        self.id = id
        self.title = title
        self.zone = zone
        self.order = order
        self.icon = icon
        self.makeView = makeView
    }

    /// Панель с иконкой — SF Symbol.
    public init(
        id: PanelID, title: String, zone: PanelZone, order: Int, symbol: String,
        makeView: @escaping @MainActor (ProjectContext) -> NSView
    ) {
        self.init(id: id, title: title, zone: zone, order: order, icon: .system(symbol), makeView: makeView)
    }

    /// Панель на SwiftUI: вью оборачивается в `NSHostingView`.
    public init<Content: View>(
        id: PanelID, title: String, zone: PanelZone, order: Int, symbol: String,
        content: @escaping @MainActor (ProjectContext) -> Content
    ) {
        self.init(id: id, title: title, zone: zone, order: order, icon: .system(symbol), content: content)
    }

    public init<Content: View>(
        id: PanelID, title: String, zone: PanelZone, order: Int, icon: PanelIcon,
        content: @escaping @MainActor (ProjectContext) -> Content
    ) {
        self.init(id: id, title: title, zone: zone, order: order, icon: icon) { context in
            NSHostingView(rootView: content(context))
        }
    }
}

/// Кнопка-иконка в шапке зоны панели (например, Select Opened File у дерева проекта).
public struct PanelHeaderAction: Identifiable {
    public let id: String
    /// SF Symbol.
    public let symbol: String
    /// Название без сочетания; сочетание команды `command` добавляется в подсказку.
    public let title: String
    public let command: CommandID?
    public let perform: @MainActor (ProjectContext) -> Void

    public init(
        id: String, symbol: String, title: String, command: CommandID? = nil,
        perform: @escaping @MainActor (ProjectContext) -> Void
    ) {
        self.id = id
        self.symbol = symbol
        self.title = title
        self.command = command
        self.perform = perform
    }
}

/// Реестр панелей окна проекта и содержимого центральной области (редактора).
///
/// Собирается в Main и передаётся окнам. Расширение аддитивное: каждая функция регистрирует
/// свою панель вызовом `register(_:)`; регистрация с уже занятым ID заменяет прежнюю — так
/// настоящая панель вытесняет заглушку из `standard`, не трогая чужие регистрации.
public struct PanelRegistry {
    private var descriptors: [PanelID: PanelDescriptor] = [:]
    /// Содержимое центра окна; по умолчанию — заглушка редактора.
    public private(set) var makeEditorArea: @MainActor (ProjectContext) -> NSView = { _ in
        NSHostingView(rootView: PlaceholderPanelView(title: String(localized: "Editor", table: "UIWorkspace", comment: "Placeholder panel title"), symbol: "doc.text"))
    }

    public init() {}

    public mutating func register(_ descriptor: PanelDescriptor) {
        descriptors[descriptor.id] = descriptor
    }

    /// Копия реестра с добавленными (или заменёнными по ID) панелями.
    public func registering(_ panels: [PanelDescriptor]) -> PanelRegistry {
        var copy = self
        panels.forEach { copy.register($0) }
        return copy
    }

    /// Заменить содержимое центральной области (задача редактора).
    public mutating func setEditorArea(_ makeView: @escaping @MainActor (ProjectContext) -> NSView) {
        makeEditorArea = makeView
    }

    /// Копия реестра с другим содержимым центральной области.
    public func withEditorArea(_ makeView: @escaping @MainActor (ProjectContext) -> NSView) -> PanelRegistry {
        var copy = self
        copy.setEditorArea(makeView)
        return copy
    }

    /// Панели окна: у папки без git — без тех, которым нужен репозиторий.
    public func available(hasRepository: Bool) -> PanelRegistry {
        guard !hasRepository else { return self }
        var copy = self
        copy.descriptors = descriptors.filter { !$0.value.requiresRepository }
        return copy
    }

    public func descriptor(for id: PanelID) -> PanelDescriptor? {
        descriptors[id]
    }

    /// Панели зоны в порядке показа: по `order`, при равенстве — по ID.
    public func panels(in zone: PanelZone) -> [PanelDescriptor] {
        descriptors.values
            .filter { $0.zone == zone }
            .sorted { ($0.order, $0.id.rawValue) < ($1.order, $1.id.rawValue) }
    }

    /// ID панелей каждой зоны — вход модели раскладки `ProjectLayout`.
    public var panelIDsByZone: [PanelZone: [PanelID]] {
        Dictionary(uniqueKeysWithValues: PanelZone.allCases.map { zone in (zone, panels(in: zone).map(\.id)) })
    }

    /// Стандартный набор MVP: заглушки Project и Commit слева, Terminal, Git и Find снизу.
    /// Задача каждой панели регистрирует настоящую панель с тем же ID.
    public static var standard: PanelRegistry {
        var registry = PanelRegistry()
        registry.register(.placeholder(.project, String(localized: "Project", table: "UIWorkspace", comment: "Tool window title"), .left, order: 100, symbol: "folder"))
        registry.register(.placeholder(.commit, String(localized: "Commit", table: "UIWorkspace", comment: "Tool window title"), .left, order: 200, icon: .octicon(.gitCommit)).requiringRepository())
        registry.register(.placeholder(.terminal, String(localized: "Terminal", table: "UIWorkspace", comment: "Tool window title"), .bottom, order: 100, symbol: "apple.terminal"))
        registry.register(.placeholder(.gitLog, String(localized: "Git", table: "UIWorkspace", comment: "Tool window title"), .bottom, order: 200, icon: .octicon(.gitBranch)).requiringRepository())
        registry.register(.placeholder(.find, String(localized: "Find", table: "UIWorkspace", comment: "Tool window title"), .bottom, order: 300, symbol: "magnifyingglass"))
        return registry
    }
}

extension PanelDescriptor {
    /// Та же панель, доступная только в окне с git-репозиторием.
    public func requiringRepository() -> PanelDescriptor {
        var copy = self
        copy.requiresRepository = true
        return copy
    }

    /// Заглушка панели, которая ещё не реализована.
    public static func placeholder(
        _ id: PanelID, _ title: String, _ zone: PanelZone, order: Int, symbol: String
    ) -> PanelDescriptor {
        placeholder(id, title, zone, order: order, icon: .system(symbol))
    }

    public static func placeholder(
        _ id: PanelID, _ title: String, _ zone: PanelZone, order: Int, icon: PanelIcon
    ) -> PanelDescriptor {
        PanelDescriptor(id: id, title: title, zone: zone, order: order, icon: icon) { (_: ProjectContext) in
            PlaceholderPanelView(title: title, icon: icon)
        }
    }
}

/// Пустая панель: значок и название по центру.
public struct PlaceholderPanelView: View {
    let title: String
    let icon: PanelIcon

    public init(title: String, symbol: String) {
        self.init(title: title, icon: .system(symbol))
    }

    public init(title: String, icon: PanelIcon) {
        self.title = title
        self.icon = icon
    }

    public var body: some View {
        VStack(spacing: 8) {
            PanelIconView(icon: icon, size: 28).fontWeight(.light)
            Text(title).font(.system(size: 13))
        }
        .foregroundStyle(Color.theme(.textDisabled))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.theme(.panelBackground))
    }
}

/// Браузеры недоступны: окно собрано без адаптера системы (тесты, превью).
struct UnavailableWebBrowsers: WebBrowserOpening {
    func installedApplications() -> [WebBrowserCandidate] { [] }

    func open(fileAtPath path: String, in browser: WebBrowser?) async throws(WebBrowserError) {
        throw WebBrowserError(message: String(localized: "Opening in the browser is not available", table: "UIWorkspace", comment: "Error when the service is not wired"))
    }
}

/// Файлы недоступны: окно собрано без адаптера файловой системы (тесты, превью).
struct UnavailableTextFiles: TextFileAccess {
    func read(_ path: RepoPath, maxBytes: Int) async throws(EditorFileError) -> FileReadResult {
        throw EditorFileError(kind: .other, message: String(localized: "Reading files is not available", table: "UIWorkspace", comment: "Error when the service is not wired"))
    }

    func write(_ bytes: [UInt8], to path: RepoPath) async throws(EditorFileError) {
        throw EditorFileError(kind: .other, message: String(localized: "Writing files is not available", table: "UIWorkspace", comment: "Error when the service is not wired"))
    }
}

extension ProjectContext {
    /// Переход из диффа в файл окна проекта для всех встроенных вьюеров.
    public var diffSourceJump: DiffSourceJumpAction {
        DiffSourceJumpAction(
            exists: { [editor] path in await editor.canOpen(path) },
            open: { [weak self] path, line in self?.openFile(path, line: line) })
    }
}
