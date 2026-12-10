import AppKit
import Core
import SwiftUI

/// Зависимости окон проектов, собранные в Main: реестр панелей, хранилище раскладки
/// и фабрика модели репозитория (git-адаптер в UI не виден).
public struct ProjectWindowEnvironment {
    public var panels: PanelRegistry
    public var layoutStore: any WindowLayoutStore
    public var makeRepository: @MainActor (ProjectLocation) -> Repository

    public init(
        panels: PanelRegistry, layoutStore: any WindowLayoutStore,
        makeRepository: @escaping @MainActor (ProjectLocation) -> Repository
    ) {
        self.panels = panels
        self.layoutStore = layoutStore
        self.makeRepository = makeRepository
    }
}

/// Окно проекта: одно на репозиторий. Внутри — фиксированные зоны панелей вокруг редактора
/// и статус-бар (`MainLayoutViewController`).
@MainActor
public final class MainWindowController: NSWindowController, NSWindowDelegate {
    public let project: ProjectLocation
    /// Модель репозитория, раскладка и проект — то же, что получают панели.
    public let context: ProjectContext
    /// Окно закрыто пользователем или приложением; ставит `WindowManager`.
    var onClose: () -> Void = {}

    public init(project: ProjectLocation, environment: ProjectWindowEnvironment) {
        self.project = project
        let registry = environment.panels
        let layout = ProjectLayout(project: project, panels: registry.panelIDsByZone, store: environment.layoutStore)
        context = ProjectContext(project: project, repository: environment.makeRepository(project), layout: layout)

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
        window.title = project.name
        window.subtitle = project.path
        window.representedURL = URL(fileURLWithPath: project.path, isDirectory: true)
        window.tabbingMode = .disallowed
        window.backgroundColor = .theme(.windowBackground)
        window.contentViewController = MainLayoutViewController(context: context, registry: registry)
        window.setContentSize(NSSize(width: 1200, height: 800))
        window.center()
        // Размер и место окна запоминаются для каждого проекта отдельно.
        window.setFrameAutosaveName("project:\(project.path)")
        super.init(window: window)
        window.delegate = self
        refreshRepository()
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

    /// Открыть панель и показать её зону.
    public func showPanel(_ panel: PanelID) {
        context.layout.showPanel(panel)
    }

    /// Показать или скрыть зону целиком.
    public func toggleZone(_ zone: PanelZone) {
        context.layout.toggleZone(zone)
    }

    // MARK: NSWindowDelegate

    public func windowDidBecomeKey(_ notification: Notification) {
        // Пока нет наблюдателя FSEvents, состояние перечитывается при возврате к окну.
        refreshRepository()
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

    private var layoutController: MainLayoutViewController? {
        window?.contentViewController as? MainLayoutViewController
    }

    public func windowWillClose(_ notification: Notification) {
        onClose()
    }

    private func refreshRepository() {
        let repository = context.repository
        Task { await repository.refresh() }
    }
}
