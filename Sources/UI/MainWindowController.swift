import AppKit
import Core
import SwiftUI

/// Зависимости окон проектов, собранные в Main: реестр панелей, хранилище раскладки,
/// фабрика модели репозитория (git-адаптер в UI не виден) и наблюдение за файлами.
public struct ProjectWindowEnvironment {
    public var panels: PanelRegistry
    public var layoutStore: any WindowLayoutStore
    /// Наблюдение за файлами окна (FSEvents); `nil` — без автообновления.
    public var fileWatching: (any FileWatchingFactory)?
    public var makeRepository: @MainActor (ProjectLocation) -> Repository
    /// Вкладки редактора окна (адаптер файлов и подсветка подключаются в Main);
    /// `nil` — редактор без доступа к файлам.
    /// Второй аргумент — репозиторий окна; `nil` — папка без git (без отметок на полях).
    public var makeEditor: (@MainActor (RepositoryRoot, Repository?) -> EditorSession)?
    /// Пауза в наборе до автосохранения редактора.
    public var autosaveIdleDelay: Duration = EditorAutosave.defaultIdleDelay
    /// Режим Markdown-вкладок, общий для всех окон; `nil` — у каждого окна свой, без сохранения.
    public var markdownViewMode: MarkdownViewModeModel?
    /// Схемы предпросмотра Markdown (Main: адаптер Diagrams), общие для всех окон; `nil` — без них.
    public var diagrams: DiagramLibrary?
    /// Режим списков изменённых файлов, общий для всех окон; `nil` — у каждого окна свой, без сохранения.
    public var commitFileListMode: CommitFileListViewModeModel?
    /// История сообщений коммитов по проектам (Main, UserDefaults); `nil` — только в памяти окна.
    public var commitMessageHistory: (any CommitMessageHistoryStore)?
    /// Настройки push (Main, UserDefaults), общие для всех окон и Settings; `nil` — у каждого окна свои, без сохранения.
    public var pushSettings: PushSettingsModel?
    /// Браузеры системы (Main); `nil` — «Open in Browser» без браузеров.
    public var webBrowsers: (any WebBrowserOpening)?
    /// Индекс символов окна: Main собирает адаптеры (Syntax, SymbolStore, FileSystem) и подписывает
    /// его на `watcher.changes`; `nil` — без навигации по символам.
    public var makeSymbolIndex: (@MainActor (RepositoryRoot, Repository?, WorkspaceWatcher?) -> SymbolIndex?)?

    /// Файловые операции дерева проекта (Main: адаптер FileSystem); `nil` — без них.
    public var fileOperating: (any FileOperating)?

    public init(
        panels: PanelRegistry, layoutStore: any WindowLayoutStore,
        fileWatching: (any FileWatchingFactory)? = nil,
        makeRepository: @escaping @MainActor (ProjectLocation) -> Repository,
        makeEditor: (@MainActor (RepositoryRoot, Repository?) -> EditorSession)? = nil
    ) {
        self.panels = panels
        self.layoutStore = layoutStore
        self.fileWatching = fileWatching
        self.makeRepository = makeRepository
        self.makeEditor = makeEditor
    }
}

/// Окно проекта: одно на репозиторий или папку без git. Внутри — фиксированные зоны панелей вокруг редактора
/// и статус-бар (`MainLayoutViewController`).
@MainActor
public final class MainWindowController: NSWindowController, NSWindowDelegate {
    public let project: ProjectLocation
    /// Модель репозитория, раскладка и проект — то же, что получают панели.
    public let context: ProjectContext
    /// Окно закрыто пользователем или приложением; ставит `WindowManager`.
    var onClose: () -> Void = {}
    /// Действия попапа проектов в заголовке; ставит `WindowManager`.
    var projectMenuActions = ProjectMenuActions()
    /// Указания монитора открытых файлов редактору (перечитать, удалён); до закрытия окна.
    private var editorDiskSync: Task<Void, Never>?

    /// Открывает панель конфликтов, когда операция остановилась на конфликтах.
    private var conflictsAutoShow: ConflictsAutoShow?
    /// Попап Go to Symbol окна; создаётся при первом показе.
    private var symbolSearch: SymbolSearchPopup?

    /// - Parameter hasRepository: `false` — папка без git: окно без модели `Repository`
    ///   и без панелей, которым она нужна.
    public init(project: ProjectLocation, hasRepository: Bool = true, environment: ProjectWindowEnvironment) {
        self.project = project
        let registry = environment.panels.available(hasRepository: hasRepository)
        let layout = ProjectLayout(project: project, panels: registry.panelIDsByZone, store: environment.layoutStore)
        let repository = hasRepository ? environment.makeRepository(project) : nil
        let root = repository?.root ?? RepositoryRoot(path: project.path)
        let openFiles = environment.fileWatching?.makeOpenFilesMonitor(root: root)
        let watcher = environment.fileWatching?.makeWatcher(root: root, repository: repository, openFiles: openFiles)
        context = ProjectContext(
            project: project, repository: repository, layout: layout, watcher: watcher, openFiles: openFiles,
            editor: environment.makeEditor?(root, repository), markdownViewMode: environment.markdownViewMode,
            commitFileListMode: environment.commitFileListMode,
            webBrowsers: environment.webBrowsers, pushSettings: environment.pushSettings, symbols: environment.makeSymbolIndex?(root, repository, watcher),
            fileOperating: environment.fileOperating, commitMessageHistory: environment.commitMessageHistory,
            diagrams: environment.diagrams)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1200, height: 800),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        // Окно живёт столько же, сколько контроллер: ARC, а не AppKit release-on-close.
        window.isReleasedWhenClosed = false
        // Восстановление окон ведёт Workspace, не системная state restoration.
        window.isRestorable = false
        // Заголовок виден в меню Window и Mission Control; в окне его место занимают кнопки
        // проекта и ветки. `representedURL` не задаётся: меню пути заменяет попап проекта.
        window.title = project.name
        window.titleVisibility = .hidden
        window.tabbingMode = .disallowed
        window.backgroundColor = .theme(.windowBackground)
        window.contentViewController = MainLayoutViewController(context: context, registry: registry)
        window.setContentSize(NSSize(width: 1200, height: 800))
        window.center()
        // Размер и место окна запоминаются для каждого проекта отдельно.
        window.setFrameAutosaveName("project:\(project.path)")
        super.init(window: window)
        window.addTitlebarAccessoryViewController(
            TitlebarButtonsController(context: context) { [weak self] in self?.projectMenuActions ?? ProjectMenuActions() })
        window.delegate = self
        context.bringWindowToFront = { [weak window] in
            NSApp.activate()
            window?.makeKeyAndOrderFront(nil)
        }
        context.presentBrowserFailure = { [weak window] in BrowserFailureAlert.show($0, in: window) }
        // Push (⇧⌘K, попап веток, Commit and Push) открывает окно Push Commits этого окна проекта.
        context.branches?.presentPushWindow = { [weak self] in
            guard let self else { return }
            PushWindows.show(in: self.context, projectWindow: self.window)
        }
        conflictsAutoShow = repository.map { ConflictsAutoShow(repository: $0, layout: layout) }
        startAutosave(idleDelay: environment.autosaveIdleDelay)
        refreshRepository()
        startWatching()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    // MARK: Команды раскладки (для меню и keymap)

    /// Кнопка панели: открыть её либо спрятать зону, если панель уже открыта.
    public func togglePanel(_ panel: PanelID) {
        context.layout.togglePanel(panel)
    }

    /// ⌥⌘O: попап Go to Symbol; без индекса символов ничего не делает.
    public func showGoToSymbol() {
        guard let index = context.symbols else { return }
        let popup =
            symbolSearch
            ?? SymbolSearchPopup(model: SymbolSearchModel(index: index), owner: self) { [weak context] in
                context?.open($0)
            }
        symbolSearch = popup
        popup.show()
    }

    /// Открыть панель и показать её зону.
    public func showPanel(_ panel: PanelID) {
        context.layout.showPanel(panel)
    }

    /// Показать или скрыть зону целиком.
    public func toggleZone(_ zone: PanelZone) {
        context.layout.toggleZone(zone)
    }

    /// ⌘W: закрыть выбранную вкладку редактора, где бы ни стоял фокус. Файл с несохранёнными
    /// правками — после вопроса «Сохранить?»; дифф — сразу. Нет вкладок — сигнал,
    /// окно остаётся открытым (окно закрывает Close Project, ⇧⌘W).
    public func closeSelectedTab() {
        let editor = context.editor
        switch editor.selectedTab {
        case .file(let path): editor.closeAsking(path, in: window)
        case .diff: editor.closeDiff()
        case nil: NSSound.beep()
        }
    }

    // MARK: NSWindowDelegate

    public func windowDidBecomeKey(_ notification: Notification) {
        // Страховка к наблюдателю FSEvents: при возврате к окну состояние перечитывается
        // (наблюдение могло не запуститься, а изменения игнорируемых путей не приходят).
        refreshRepository()
    }

    /// Окно потеряло фокус (другое окно, другое приложение): несохранённые правки — на диск,
    /// как в PhpStorm. Пока открыт лист (вопрос «Сохранить?»), не сохраняем: решает пользователь.
    public func windowDidResignKey(_ notification: Notification) {
        guard let autosave = context.editor.autosave else { return }
        Task { await autosave.saveNow() }
    }

    public func windowDidEndLiveResize(_ notification: Notification) {
        layoutController?.reapplyLayout()
    }

    public func windowDidResize(_ notification: Notification) {
        // Зум, выход из полного экрана, смена дисплея: без живого изменения размера.
        if window?.inLiveResize == false {
            layoutController?.reapplyLayout()
        }
    }

    /// Работают ли оболочки в терминале окна (пересоздание окна их завершит).
    var hasRunningTerminals: Bool {
        (layoutController?.loadedPanelView(for: .terminal) as? TerminalPanelView)?.hasRunningSessions == true
    }

    private var layoutController: MainLayoutViewController? {
        window?.contentViewController as? MainLayoutViewController
    }

    /// Несохранённые правки в редакторе: спросить, сохранить ли их, до закрытия окна.
    public func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard context.editor.hasUnsavedChanges else { return true }
        context.editor.confirmClosingWindow(sender) { [weak sender] shouldClose in
            guard shouldClose, let sender else { return }
            // close() не спрашивает windowShouldClose повторно; windowWillClose сообщит WindowManager.
            sender.close()
        }
        return false
    }

    public func windowWillClose(_ notification: Notification) {
        context.watcher?.stop()
        symbolSearch?.close()
        context.symbols?.stop()
        editorDiskSync?.cancel()
        context.editor.autosave?.cancel()
        onClose()
    }

    /// Запуск наблюдения FSEvents: изменения на диске обновляют модель репозитория и панели.
    /// Не запустилось (не прочиталась раскладка репозитория) — остаётся обновление при
    /// возврате к окну.
    private func startWatching() {
        if let openFiles = context.openFiles {
            let editor = context.editor
            editorDiskSync = Task { await editor.followDiskChanges(of: openFiles) }
        }
        context.symbols?.start()
        guard let watcher = context.watcher else { return }
        Task { try? await watcher.start() }
    }

    /// Автосохранение редактора: после паузы в наборе и при потере фокуса окна. Файл с
    /// конфликтом «изменён на диске» ждёт решения в баннере; после записи состояние
    /// репозитория перечитывается сразу (панель коммита видит файл и без FSEvents).
    private func startAutosave(idleDelay: Duration) {
        let editor = context.editor
        let openFiles = context.openFiles
        let repository = context.repository
        editor.autosave = EditorAutosave(
            session: editor, idleDelay: idleDelay,
            isBlocked: { [weak openFiles] path in openFiles?.isAwaitingResolution(path) ?? false },
            isPaused: { [weak self] in self?.window?.attachedSheet != nil },
            didSave: { await repository?.refresh() })
    }

    private func refreshRepository() {
        guard let repository = context.repository else { return }
        Task { await repository.refresh() }
    }
}
