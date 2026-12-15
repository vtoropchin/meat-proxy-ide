import AppKit
import Core

/// Что видит команда в момент вызова и проверки доступности.
@MainActor
public struct CommandContext {
    /// Окна рабочего пространства (Open, Clone, Welcome); `nil` в тестах.
    public let windows: WindowManager?
    /// Ключевое окно проекта — цель команд окна; `nil`, если ключевое окно не окно проекта.
    public let projectWindow: MainWindowController?
    /// Ключевое окно (любое: проекта, Welcome, диффа); цель закрытия окна не проекта.
    public let keyWindow: NSWindow?

    public init(
        windows: WindowManager?, projectWindow: MainWindowController?, keyWindow: NSWindow? = NSApp.keyWindow
    ) {
        self.windows = windows
        self.projectWindow = projectWindow
        self.keyWindow = keyWindow
    }
}

/// Поведение команды.
public enum CommandAction {
    /// Своё действие и доступность.
    case perform(isEnabled: @MainActor (CommandContext) -> Bool, run: @MainActor (CommandContext) -> Void)
    /// Стандартное действие по цепочке ответчиков AppKit (Copy, Undo, Close): доступность
    /// решает тот, кто его обрабатывает, — поле ввода, окно, приложение.
    case responder(Selector)
    /// Функция ещё не подключена: пункт меню виден с сочетанием, но недоступен.
    case unavailable
}

/// Команда (action JetBrains): описание для меню и keymap плюс поведение.
public struct Command {
    public let spec: CommandSpec
    public let action: CommandAction
    /// Название пункта меню, зависящее от окна (⌘W: «Close Tab» / «Close Window»);
    /// `nil` — берётся `spec.title`.
    public var contextTitle: (@MainActor (CommandContext) -> String)?

    public var id: CommandID { spec.id }

    public init(spec: CommandSpec, action: CommandAction) {
        self.spec = spec
        self.action = action
    }

    /// Команда со своим действием. `shortcut` — сочетание, если keymap его не задаёт.
    public init(
        id: CommandID, title: String, menu: MenuPlacement?, shortcut: Shortcut? = nil,
        isEnabled: @escaping @MainActor (CommandContext) -> Bool = { _ in true },
        perform: @escaping @MainActor (CommandContext) -> Void
    ) {
        self.init(
            spec: CommandSpec(id: id, title: title, menu: menu, defaultShortcut: shortcut),
            action: .perform(isEnabled: isEnabled, run: perform))
    }

    /// Команда цепочки ответчиков AppKit.
    public static func responder(
        _ id: CommandID, _ title: String, _ menu: MenuPlacement, _ selector: Selector
    ) -> Command {
        Command(spec: CommandSpec(id: id, title: title, menu: menu), action: .responder(selector))
    }

    /// Заглушка команды, которую подключит задача её функции регистрацией с тем же ID.
    public static func unavailable(_ id: CommandID, _ title: String, _ menu: MenuPlacement) -> Command {
        Command(spec: CommandSpec(id: id, title: title, menu: menu), action: .unavailable)
    }

    /// Команда окна проекта: доступна, когда ключевое окно — окно проекта.
    public static func projectWindow(
        _ id: CommandID, _ title: String, _ menu: MenuPlacement,
        isEnabled: @escaping @MainActor (MainWindowController) -> Bool = { _ in true },
        perform: @escaping @MainActor (MainWindowController) -> Void
    ) -> Command {
        Command(
            id: id, title: title, menu: menu,
            isEnabled: { context in context.projectWindow.map(isEnabled) ?? false },
            perform: { context in context.projectWindow.map(perform) })
    }

    /// ⌘W. В окне проекта закрывает выбранную вкладку редактора (файл — с вопросом о
    /// несохранённых правках, дифф коммита — сразу; нет вкладок — сигнал, окно остаётся).
    /// В любом другом окне (Welcome, диффы, аккаунты) закрывает само окно.
    static var closeTab: Command {
        var command = Command(
            id: .closeTab, title: "Close Tab", menu: MenuPlacement(.file, group: 9, order: 100),
            isEnabled: { context in
                context.projectWindow != nil || context.keyWindow?.styleMask.contains(.closable) == true
            },
            perform: { context in
                if let projectWindow = context.projectWindow {
                    projectWindow.closeSelectedTab()
                } else {
                    context.keyWindow?.closeAskingDelegate()
                }
            })
        command.contextTitle = { $0.projectWindow == nil ? "Close Window" : "Close Tab" }
        return command
    }

    /// Кнопка окна инструментов (⌘1, ⌘9, ⌥F12): открыть панель или спрятать её зону.
    public static func toggleToolWindow(_ id: CommandID, _ title: String, panel: PanelID, order: Int) -> Command {
        projectWindow(
            id, title, MenuPlacement(.view, group: 0, order: order),
            isEnabled: { $0.context.layout.zone(of: panel) != nil },
            perform: { $0.togglePanel(panel) })
    }
}

/// Реестр команд приложения. Собирается в Main, по нему строятся главное меню и keymap.
///
/// Расширение аддитивное, как у `PanelRegistry`: каждая функция регистрирует свои команды;
/// регистрация с уже занятым ID заменяет прежнюю — так настоящая команда вытесняет заглушку
/// из `standard`, не трогая чужие.
@MainActor
public struct CommandRegistry {
    private var commands: [CommandID: Command] = [:]

    public init() {}

    public mutating func register(_ command: Command) {
        commands[command.id] = command
    }

    public mutating func register(_ commands: [Command]) {
        commands.forEach { register($0) }
    }

    /// Копия реестра с добавленными (или заменёнными по ID) командами.
    public func registering(_ commands: [Command]) -> CommandRegistry {
        var copy = self
        copy.register(commands)
        return copy
    }

    public func command(for id: CommandID) -> Command? {
        commands[id]
    }

    /// Итоговые сочетания, структура меню и ошибки регистрации.
    public func catalog(keymap: Keymap) -> CommandCatalog {
        CommandCatalog(specs: commands.values.map(\.spec), keymap: keymap)
    }

    /// Команды MVP. Окна инструментов и Find in Files работают через панели окна проекта;
    /// Push, Update Project, Show Diff, Rollback, Search Everywhere и Recent Files — заглушки,
    /// которые заменяют задачи этих функций.
    public static var standard: CommandRegistry {
        var registry = CommandRegistry()
        registry.register([
            .responder(.hideApp, "Hide {app}", MenuPlacement(.app, group: 0, order: 100), #selector(NSApplication.hide(_:))),
            .responder(.quit, "Quit {app}", MenuPlacement(.app, group: 9, order: 100), #selector(NSApplication.terminate(_:))),

            Command(id: .openProject, title: "Open…", menu: MenuPlacement(.file, group: 0, order: 100)) {
                $0.windows?.openDocument(nil)
            },
            Command(id: .cloneRepository, title: "Clone Repository…", menu: MenuPlacement(.file, group: 0, order: 200)) {
                $0.windows?.cloneRepository(nil)
            },
            Command(id: .welcomeScreen, title: "Welcome Screen", menu: MenuPlacement(.file, group: 0, order: 300)) {
                $0.windows?.showWelcomeWindow(nil)
            },
            .closeTab,
            // Закрывает окно проекта через `windowShouldClose`: вопрос о несохранённых правках тот же,
            // что у кнопки закрытия.
            .projectWindow(.closeProject, "Close Project", MenuPlacement(.file, group: 9, order: 200)) {
                $0.window?.closeAskingDelegate()
            },

            .responder(.undo, "Undo", MenuPlacement(.edit, group: 0, order: 100), Selector(("undo:"))),
            .responder(.redo, "Redo", MenuPlacement(.edit, group: 0, order: 200), Selector(("redo:"))),
            .responder(.cut, "Cut", MenuPlacement(.edit, group: 1, order: 100), #selector(NSText.cut(_:))),
            .responder(.copy, "Copy", MenuPlacement(.edit, group: 1, order: 200), #selector(NSText.copy(_:))),
            .responder(.paste, "Paste", MenuPlacement(.edit, group: 1, order: 300), #selector(NSText.paste(_:))),
            .responder(.selectAll, "Select All", MenuPlacement(.edit, group: 1, order: 400), #selector(NSText.selectAll(_:))),
            .projectWindow(
                .findInFiles, "Find in Files…", MenuPlacement(.edit, group: 2, order: 100),
                isEnabled: { $0.context.layout.zone(of: .find) != nil },
                perform: { $0.showPanel(.find) }),

            .toggleToolWindow(.projectToolWindow, "Project", panel: .project, order: 100),
            .toggleToolWindow(.commitToolWindow, "Commit", panel: .commit, order: 200),
            .toggleToolWindow(.findToolWindow, "Find", panel: .find, order: 300),
            .toggleToolWindow(.gitToolWindow, "Git", panel: .gitLog, order: 400),
            .toggleToolWindow(.terminalToolWindow, "Terminal", panel: .terminal, order: 500),

            .unavailable(.searchEverywhere, "Search Everywhere", MenuPlacement(.navigate, group: 0, order: 100)),
            .unavailable(.recentFiles, "Recent Files", MenuPlacement(.navigate, group: 0, order: 200)),

            .projectWindow(
                .commit, "Commit…", MenuPlacement(.git, group: 0, order: 100),
                isEnabled: { $0.context.layout.zone(of: .commit) != nil },
                perform: { $0.showPanel(.commit) }),
            .unavailable(.push, "Push…", MenuPlacement(.git, group: 0, order: 200)),
            .unavailable(.updateProject, "Update Project…", MenuPlacement(.git, group: 0, order: 300)),
            .unavailable(.showDiff, "Show Diff", MenuPlacement(.git, group: 1, order: 100)),
            .unavailable(.rollback, "Rollback…", MenuPlacement(.git, group: 1, order: 200)),

            .responder(.minimizeWindow, "Minimize", MenuPlacement(.window, group: 0, order: 100), #selector(NSWindow.performMiniaturize(_:))),
        ])
        return registry
    }
}

extension NSWindow {
    /// Закрыть окно, как кнопка закрытия: сначала `windowShouldClose` делегата.
    ///
    /// Не `performClose(_:)`: тот имитирует нажатие кнопки (`NSButtonCell.performClick`) и крутит
    /// вложенный цикл событий. Цикл выполняет блоки, поставленные главному циклу, в том числе
    /// остановку `CFRunLoopRun` исполнителя Swift Concurrency: в процессе с асинхронным `main`
    /// (тесты Swift Testing) внешний цикл заканчивается, и процесс выходит с кодом 0 посреди прогона.
    func closeAskingDelegate() {
        if let delegate, delegate.windowShouldClose?(self) == false { return }
        close()
    }
}
