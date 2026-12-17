import AppKit
import Core
import SwiftUI

/// Окна рабочего пространства: Welcome и по окну на проект. Реализует выход `Workspace`
/// и переводит действия пользователя в его вызовы. Решений о проектах не принимает.
@MainActor
public final class WindowManager: NSObject, WorkspacePresenter {
    private let product: ProductInfo
    private let projectEnvironment: ProjectWindowEnvironment
    private var workspace: Workspace?
    private var projectWindows: [ProjectLocation: MainWindowController] = [:]
    private let welcomeModel = WelcomeModel()
    /// Welcome создаётся при первом показе: запуск с восстановленным проектом его не строит.
    private var welcomeWindow: NSWindow?
    /// Согласие закрыть работающие терминалы окна перед его пересозданием (подменяется в тестах).
    var confirmClosingTerminals: @MainActor (NSWindow) async -> Bool = { window in
        let alert = NSAlert()
        alert.messageText = String(localized: "Initialize a Git repository?", table: "UIWorkspace", comment: "Alert title")
        alert.informativeText = String(localized: "The project window will reopen, and its terminal sessions will be terminated.", table: "UIWorkspace", comment: "Alert text")
        alert.addButton(withTitle: String(localized: "Initialize", table: "UIWorkspace", comment: "Alert button"))
        alert.addButton(withTitle: String(localized: "Cancel", table: "UIWorkspace", comment: "Button"))
        return await alert.beginSheetModal(for: window) == .alertFirstButtonReturn
    }
    /// Выбор папки проекта для «Open…» (подменяется в тестах).
    var folderChooser: any ProjectFolderChoosing = OpenPanelFolderChooser()
    private var isChoosingFolder = false
    /// Окно проекта показано (для смоук-замера бюджета в Main).
    public var onProjectWindowShown: ((MainWindowController) -> Void)?

    public init(product: ProductInfo, projectEnvironment: ProjectWindowEnvironment) {
        self.product = product
        self.projectEnvironment = projectEnvironment
        super.init()
        welcomeModel.onOpen = { [weak self] in self?.chooseAndOpen() }
        welcomeModel.onOpenRecent = { [weak self] project in self?.openRecent(project) }
        welcomeModel.onRemoveRecent = { [weak self] project in self?.workspace?.removeFromRecent(project) }
        welcomeModel.onClone = { [weak self] request in self?.clone(request) }
        welcomeModel.onDrop = { [weak self] urls in self?.openFolders(urls) ?? false }
    }

    /// Связь с вариантом использования; вызывается один раз из Main после создания `Workspace`.
    public func attach(_ workspace: Workspace) {
        self.workspace = workspace
    }

    // MARK: Команды меню

    @objc public func openDocument(_ sender: Any?) {
        chooseAndOpen()
    }

    @objc public func showWelcomeWindow(_ sender: Any?) {
        workspace?.showWelcome()
    }

    @objc public func cloneRepository(_ sender: Any?) {
        workspace?.showWelcome()
        welcomeModel.isCloneSheetPresented = true
    }

    // MARK: WorkspacePresenter

    public func showProjectWindow(for project: ProjectLocation, hasRepository: Bool) {
        let controller = MainWindowController(
            project: project, hasRepository: hasRepository, environment: projectEnvironment)
        controller.onClose = { [weak self] in
            guard let self else { return }
            workspace?.projectWindowClosed(project)
            // Контроллер — делегат закрывающегося окна: отпускаем его после выхода из колбэка.
            DispatchQueue.main.async { [weak self] in
                self?.projectWindows[project] = nil
            }
        }
        controller.projectMenuActions = projectMenuActions()
        projectWindows[project] = controller
        controller.showWindow(nil)
        onProjectWindowShown?(controller)
    }

    /// Попап проектов в заголовке окна: те же пути, что у меню File и Welcome.
    func projectMenuActions() -> ProjectMenuActions {
        ProjectMenuActions(
            projects: { [weak self] in
                guard let workspace = self?.workspace else { return ([], []) }
                return (workspace.openProjects, workspace.recent.items)
            },
            chooseAndOpen: { [weak self] in self?.chooseAndOpen() },
            clone: { [weak self] in self?.cloneRepository(nil) },
            focus: { [weak self] project in self?.focusProjectWindow(for: project) },
            openRecent: { [weak self] project in self?.openRecent(project) })
    }

    /// Открыть проект из списка недавних (Welcome и попап проектов в заголовке окна).
    private func openRecent(_ project: ProjectLocation) {
        run { await $0.open(path: project.path) }
    }

    /// Git ▸ Initialize Git Repository для окна папки без git.
    public func initializeRepository(for project: ProjectLocation) {
        run { await $0.initializeRepository(in: project) }
    }

    public func prepareToInitializeRepository(for project: ProjectLocation) async -> Bool {
        guard let controller = projectWindows[project] else { return false }
        if controller.hasRunningTerminals, let window = controller.window {
            guard await confirmClosingTerminals(window) else { return false }
        }
        return await saveEdits(of: controller)
    }

    public func replaceProjectWindow(for project: ProjectLocation) async {
        guard let old = projectWindows[project] else { return }
        // Правки, набранные, пока работал `git init`: окно закрывается без вопросов.
        guard await saveEdits(of: old), projectWindows[project] === old else { return }
        let editor = old.context.editor
        let paths = editor.documents.map(\.path)
        let selected = editor.selectedPath
        old.onClose = {}
        projectWindows[project] = nil
        // Имя автосохранения рамки одно на проект: пока им владеет старое окно, новое его не получит.
        old.window?.setFrameAutosaveName("")
        old.close()
        showProjectWindow(for: project, hasRepository: true)
        guard let fresh = projectWindows[project]?.context.editor else { return }
        for path in paths { await fresh.open(path) }
        if let selected { fresh.select(selected) }
    }

    /// Записать правки вкладок окна. Конфликт «изменён на диске» и ошибка записи — сообщение и `false`.
    private func saveEdits(of controller: MainWindowController) async -> Bool {
        let context = controller.context
        let editor = context.editor
        var failed: [RepoPath] = []
        // Пока шла запись, в вкладках могли набрать ещё: окно закроется без вопросов, поэтому
        // записываем, пока правок не останется. Идущее автосохранение `saveIfModified` дожидается.
        for _ in 0..<5 where editor.hasUnsavedChanges {
            failed = []
            for path in editor.unsavedDocuments.map(\.path) {
                let saved = await editor.saveIfModified(path) { context.openFiles?.isAwaitingResolution($0) == true }
                if !saved { failed.append(path) }
            }
            if !failed.isEmpty { break }
        }
        if failed.isEmpty { failed = editor.unsavedDocuments.map(\.path) }
        guard !failed.isEmpty else { return true }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = String(localized: "Could not save open files", table: "UIWorkspace", comment: "Alert title")
        alert.informativeText = failed.map(\.rawValue).joined(separator: "\n")
        if let window = controller.window {
            alert.beginSheetModal(for: window) { _ in }
        }
        return false
    }

    /// Окно открытого проекта (для команд меню и keymap, действующих на окно).
    public func projectWindow(for project: ProjectLocation) -> MainWindowController? {
        projectWindows[project]
    }

    /// Есть ли несохранённые правки в редакторе какого-либо окна проекта.
    public var hasUnsavedChanges: Bool {
        projectWindows.values.contains { $0.context.editor.hasUnsavedChanges }
    }

    /// Сколько окон проектов открыто (для вопроса при выходе).
    public var openProjectCount: Int { projectWindows.count }

    /// Перед выходом из приложения: окна с несохранёнными правками по очереди спрашивают
    /// «Сохранить?». `completion(false)` — пользователь отменил или запись не удалась.
    public func confirmTermination(completion: @escaping (Bool) -> Void) {
        let pending = projectWindows.values.filter { $0.context.editor.hasUnsavedChanges }
        func ask(_ rest: ArraySlice<MainWindowController>) {
            guard let controller = rest.first else {
                completion(true)
                return
            }
            controller.window?.makeKeyAndOrderFront(nil)
            controller.context.editor.confirmClosingWindow(controller.window) { proceed in
                if proceed { ask(rest.dropFirst()) } else { completion(false) }
            }
        }
        ask(pending[...])
    }

    /// Окно проекта, которое сейчас ключевое (цель команд меню и keymap); `nil` — не окно проекта.
    public var keyProjectWindow: MainWindowController? {
        NSApp.keyWindow?.windowController as? MainWindowController
    }

    public func focusProjectWindow(for project: ProjectLocation) {
        projectWindows[project]?.window?.makeKeyAndOrderFront(nil)
    }

    public func showWelcome(recent: [ProjectLocation]) {
        welcomeModel.recent = recent
        let window = welcomeWindow ?? makeWelcomeWindow()
        welcomeWindow = window
        window.makeKeyAndOrderFront(nil)
    }

    public func hideWelcome() {
        welcomeWindow?.orderOut(nil)
    }

    /// Построено ли окно Welcome (для тестов бюджета).
    var isWelcomeWindowLoaded: Bool { welcomeWindow != nil }

    public func showCloneProgress(_ inProgress: Bool) {
        welcomeModel.isCloning = inProgress
    }

    public func showError(_ error: WorkspaceError) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        switch error {
        case let .folderNotFound(path):
            alert.messageText = String(localized: "Cannot open the folder", table: "UIWorkspace", comment: "Alert title")
            alert.informativeText = path
        case let .repositoryLookupFailed(path, message):
            alert.messageText = String(localized: "Git cannot read \(path)", table: "UIWorkspace", comment: "Alert title; %@ is a path")
            alert.informativeText = message
        case let .initFailed(path, message):
            alert.messageText = String(localized: "Cannot create a Git repository in \(path)", table: "UIWorkspace", comment: "Alert title; %@ is a path")
            alert.informativeText = message
        case let .invalidCloneURL(url):
            alert.messageText = String(localized: "Cannot clone", table: "UIWorkspace", comment: "Alert title")
            alert.informativeText = url.isEmpty ? String(localized: "Repository URL is empty.", table: "UIWorkspace", comment: "Alert text") : String(localized: "Cannot derive a folder name from \(url).", table: "UIWorkspace", comment: "Alert text; %@ is a URL")
        case let .cloneFailed(url, message):
            alert.messageText = String(localized: "Clone of \(url) failed", table: "UIWorkspace", comment: "Alert title; %@ is a URL")
            alert.informativeText = message
        }
        alert.runModal()
    }

    // MARK: Внутреннее

    /// Папки, перетащенные на Welcome; файлы и не-файловые адреса пропускаются.
    /// `false` — открывать нечего.
    func openFolders(_ urls: [URL]) -> Bool {
        let folders = urls.filter { $0.isFileURL && $0.hasDirectoryPath }
        guard !folders.isEmpty else { return false }
        for url in folders { run { await $0.open(path: url.path) } }
        return true
    }

    /// «Open…» из меню File, Welcome и попапа проектов. Панель выбора не модальная: `runModal`
    /// внутри блока главной очереди (попап зовёт действие из `DispatchQueue.main.async`) не даёт
    /// выполняться задачам `@MainActor` и блокам главной очереди, пока панель открыта.
    /// Повторный вызов при открытой панели выводит её вперёд.
    func chooseAndOpen() {
        guard !isChoosingFolder else {
            folderChooser.bringToFront()
            return
        }
        isChoosingFolder = true
        folderChooser.choose { [weak self] url in
            guard let self else { return }
            isChoosingFolder = false
            guard let url else { return }
            run { await $0.open(path: url.path) }
        }
    }

    private func clone(_ request: CloneRequest) {
        welcomeModel.cloneURL = ""
        run { await $0.clone(request) }
    }

    private func run(_ action: @escaping @MainActor (Workspace) async -> Void) {
        guard let workspace else { return }
        Task { await action(workspace) }
    }

    private func makeWelcomeWindow() -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 760, height: 460),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.title = String(localized: "Welcome to \(product.name)", table: "UIWorkspace", comment: "Welcome window title; %@ is the app name")
        window.backgroundColor = .theme(.windowBackground)
        window.contentView = NSHostingView(rootView: WelcomeView(model: welcomeModel, product: product))
        window.center()
        return window
    }
}

/// Выбор папки проекта: результат приходит в `completion` (`nil` — отмена), вызов не ждёт выбора.
@MainActor
protocol ProjectFolderChoosing {
    func choose(completion: @escaping @MainActor (URL?) -> Void)
    func bringToFront()
}

/// `NSOpenPanel` без вложенного модального цикла (`begin` вместо `runModal`).
@MainActor
final class OpenPanelFolderChooser: ProjectFolderChoosing {
    private var panel: NSOpenPanel?

    func choose(completion: @escaping @MainActor (URL?) -> Void) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.message = String(localized: "Choose a project folder", table: "UIWorkspace", comment: "Open panel message")
        self.panel = panel
        panel.begin { [weak self] response in
            MainActor.assumeIsolated {
                self?.panel = nil
                completion(response == .OK ? panel.url : nil)
            }
        }
    }

    func bringToFront() {
        panel?.makeKeyAndOrderFront(nil)
    }
}
