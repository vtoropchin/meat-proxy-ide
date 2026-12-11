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
    /// Окно проекта показано (для смоук-замера бюджета в Main).
    public var onProjectWindowShown: ((MainWindowController) -> Void)?

    public init(product: ProductInfo, projectEnvironment: ProjectWindowEnvironment) {
        self.product = product
        self.projectEnvironment = projectEnvironment
        super.init()
        welcomeModel.onOpen = { [weak self] in self?.chooseAndOpen() }
        welcomeModel.onOpenRecent = { [weak self] project in self?.run { await $0.open(path: project.path) } }
        welcomeModel.onRemoveRecent = { [weak self] project in self?.workspace?.removeFromRecent(project) }
        welcomeModel.onClone = { [weak self] request in self?.clone(request) }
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

    public func showProjectWindow(for project: ProjectLocation) {
        let controller = MainWindowController(project: project, environment: projectEnvironment)
        controller.onClose = { [weak self] in
            guard let self else { return }
            workspace?.projectWindowClosed(project)
            // Контроллер — делегат закрывающегося окна: отпускаем его после выхода из колбэка.
            DispatchQueue.main.async { [weak self] in
                self?.projectWindows[project] = nil
            }
        }
        projectWindows[project] = controller
        controller.showWindow(nil)
        onProjectWindowShown?(controller)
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
        case let .notARepository(path):
            alert.messageText = "Not a Git repository"
            alert.informativeText = path
        case let .invalidCloneURL(url):
            alert.messageText = "Cannot clone"
            alert.informativeText = url.isEmpty ? "Repository URL is empty." : "Cannot derive a folder name from \(url)."
        case let .cloneFailed(url, message):
            alert.messageText = "Clone of \(url) failed"
            alert.informativeText = message
        }
        alert.runModal()
    }

    // MARK: Внутреннее

    private func chooseAndOpen() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.message = "Choose a folder inside a Git repository"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        run { await $0.open(path: url.path) }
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
        window.title = "Welcome to \(product.name)"
        window.backgroundColor = .theme(.windowBackground)
        window.contentView = NSHostingView(rootView: WelcomeView(model: welcomeModel, product: product))
        window.center()
        return window
    }
}
