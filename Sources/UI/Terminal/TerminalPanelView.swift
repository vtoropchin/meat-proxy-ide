import AppKit
import Core
import Darwin
import SwiftTerm

extension PanelDescriptor {
    /// Встроенный терминал в нижней зоне. `launch` — как запускать оболочку в проекте
    /// (собирает Main: окружение приложения и оболочка учётной записи).
    public static func terminalPanel(
        launch: @escaping @MainActor (ProjectLocation) -> TerminalLaunch
    ) -> PanelDescriptor {
        PanelDescriptor(id: .terminal, title: String(localized: "Terminal", table: "UIWorkspace", comment: "Tool window title"), zone: .bottom, order: 100, symbol: "apple.terminal") {
            context in
            TerminalPanelView(launch: launch(context.project))
        }
    }
}

/// Панель терминала: вкладки, у каждой — своя оболочка в pty (SwiftTerm).
///
/// Вкладки и их оболочки живут, пока открыто окно: панель создаётся один раз на окно и
/// сохраняется при переключении панелей и скрытии зоны. Оболочка завершилась — вкладка
/// закрывается; окно закрывается — оболочки получают SIGHUP, как при закрытии окна терминала.
@MainActor
public final class TerminalPanelView: NSView, LocalProcessTerminalViewDelegate {
    private(set) var tabs = TerminalTabs()
    private var sessions: [TerminalTabID: LocalProcessTerminalView] = [:]
    private let launch: TerminalLaunch
    /// В тестах вкладки создаются без процессов.
    private let startsProcesses: Bool
    private let tabBar = TerminalTabBar()
    private let content = NSView()
    private let emptyState = TerminalEmptyStateView()
    private var observedWindow: NSWindow?
    private var closeObserver: (any NSObjectProtocol)?

    public convenience init(launch: TerminalLaunch) {
        self.init(launch: launch, startsProcesses: true)
    }

    init(launch: TerminalLaunch, startsProcesses: Bool) {
        self.launch = launch
        self.startsProcesses = startsProcesses
        super.init(frame: NSRect(x: 0, y: 0, width: 600, height: 240))
        wantsLayer = true
        layer?.backgroundColor = NSColor.theme(.editorBackground).cgColor
        tabBar.onSelect = { [weak self] id in self?.selectTab(id) }
        tabBar.onClose = { [weak self] id in self?.closeTab(id) }
        tabBar.onNew = { [weak self] in self?.openTab() }
        emptyState.onNew = { [weak self] in self?.openTab() }

        for view in [tabBar, content, emptyState] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            tabBar.leadingAnchor.constraint(equalTo: leadingAnchor),
            tabBar.trailingAnchor.constraint(equalTo: trailingAnchor),
            tabBar.topAnchor.constraint(equalTo: topAnchor),
            tabBar.heightAnchor.constraint(equalToConstant: TerminalTabBar.height),
            content.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            content.trailingAnchor.constraint(equalTo: trailingAnchor),
            content.topAnchor.constraint(equalTo: tabBar.bottomAnchor, constant: 2),
            content.bottomAnchor.constraint(equalTo: bottomAnchor),
            emptyState.leadingAnchor.constraint(equalTo: leadingAnchor),
            emptyState.trailingAnchor.constraint(equalTo: trailingAnchor),
            emptyState.topAnchor.constraint(equalTo: tabBar.bottomAnchor),
            emptyState.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        openTab()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    // MARK: Вкладки

    /// Новая вкладка с оболочкой в корне проекта; получает фокус.
    @discardableResult
    public func openTab() -> TerminalTabID {
        let id = tabs.open()
        let terminal = LocalProcessTerminalView(frame: content.bounds)
        terminal.processDelegate = self
        terminal.font = .editor()
        terminal.translatesAutoresizingMaskIntoConstraints = false
        palette.apply(to: terminal)
        content.addSubview(terminal)
        NSLayoutConstraint.activate([
            terminal.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            terminal.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            terminal.topAnchor.constraint(equalTo: content.topAnchor),
            terminal.bottomAnchor.constraint(equalTo: content.bottomAnchor),
        ])
        sessions[id] = terminal
        if startsProcesses {
            terminal.startProcess(
                executable: launch.executable, args: launch.arguments, environment: launch.environmentList,
                execName: launch.argv0, currentDirectory: launch.currentDirectory)
        }
        update()
        focusTerminal()
        return id
    }

    /// Выполнить команду оболочки в новой вкладке (панель конфликтов: «Ask Agent»): строка
    /// вводится в оболочку как набранная пользователем, с Enter.
    public func run(_ commandLine: String) {
        openTab()
        lastRunCommand = commandLine
        guard startsProcesses else { return }
        selectedTerminal?.send(txt: commandLine + "\r")
    }

    /// Последняя команда `run` (тесты: без процессов текст некуда отправить).
    private(set) var lastRunCommand: String?

    func selectTab(_ id: TerminalTabID) {
        tabs.select(id)
        update()
        focusTerminal()
    }

    /// Закрыть вкладку пользователем: оболочка получает SIGHUP.
    func closeTab(_ id: TerminalTabID) {
        guard let terminal = sessions.removeValue(forKey: id) else { return }
        Self.hangUp(terminal)
        terminal.removeFromSuperview()
        tabs.close(id)
        update()
        focusTerminal()
    }

    /// Вью терминала выбранной вкладки (тесты, фокус).
    var selectedTerminal: LocalProcessTerminalView? {
        tabs.selectedID.flatMap { sessions[$0] }
    }

    /// Передать клавиатуру терминалу выбранной вкладки (⌥F12, щелчок по вкладке).
    public func focusTerminal() {
        guard let window, let terminal = selectedTerminal else { return }
        window.makeFirstResponder(terminal)
    }

    /// ⌥F12 на видимой панели без фокуса: вкладок нет — открыть новую (как в JetBrains),
    /// иначе отдать клавиатуру выбранной.
    public func activate() {
        if tabs.isEmpty {
            openTab()
        } else {
            focusTerminal()
        }
    }

    /// F5, F6 и ⇧F6 — сочетания команд дерева проекта. Пункт меню глотает клавишу и будучи
    /// недоступным, поэтому терминал с фокусом забирает их раньше меню: они нужны TUI (mc, htop).
    public override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if Self.belongsToTerminal(event), let terminal = selectedTerminal, window?.firstResponder === terminal {
            terminal.keyDown(with: event)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    static func belongsToTerminal(_ event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        return switch event.keyCode {
        case 96: modifiers.isEmpty
        case 97: modifiers.isEmpty || modifiers == .shift
        default: false
        }
    }

    /// Клавиатура сейчас у терминала этой панели.
    public var hasKeyboardFocus: Bool {
        guard let responder = window?.firstResponder as? NSView else { return false }
        return responder.isDescendant(of: self)
    }

    private func update() {
        for (id, terminal) in sessions {
            terminal.isHidden = id != tabs.selectedID
        }
        tabBar.show(tabs)
        emptyState.isHidden = !tabs.isEmpty
    }

    // MARK: Тема и жизненный цикл окна

    private var palette: TerminalPalette {
        TerminalPalette.palette(for: ThemeAppearance(effectiveAppearance))
    }

    public override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        let palette = palette
        sessions.values.forEach(palette.apply(to:))
        layer?.backgroundColor = NSColor.theme(.editorBackground).cgColor
    }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // При скрытии зоны панель снимается с окна (window == nil), но окно у неё то же.
        guard let window, window !== observedWindow else { return }
        if let closeObserver { NotificationCenter.default.removeObserver(closeObserver) }
        observedWindow = window
        closeObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification, object: window, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.hangUpAll() }
        }
    }

    /// Есть ли живые оболочки (их завершит закрытие окна).
    var hasRunningSessions: Bool {
        sessions.values.contains { $0.process.running }
    }

    /// Окно закрывается: завершить все оболочки.
    func hangUpAll() {
        sessions.values.forEach(Self.hangUp)
    }

    /// SIGHUP, как при закрытии окна терминала: оболочка передаёт его своим заданиям
    /// (SIGTERM интерактивная оболочка игнорирует). Затем SIGTERM — для не-оболочек.
    /// Известный остаточный риск: между `waitpid` потока SwiftTerm и обнулением `shellPid`
    /// есть узкое окно, в котором PID уже освобождён; SwiftTerm не даёт безопасно послать
    /// произвольный сигнал, а SIGHUP нужен, чтобы оболочка передала его своим заданиям.
    private static func hangUp(_ terminal: LocalProcessTerminalView) {
        guard terminal.process.running else { return }
        let pid = terminal.process.shellPid
        if pid > 0 { kill(pid, SIGHUP) }
        terminal.terminate()
    }

    isolated deinit {
        if let closeObserver { NotificationCenter.default.removeObserver(closeObserver) }
    }

    // MARK: LocalProcessTerminalViewDelegate

    public func processTerminated(source: TerminalView, exitCode: Int32?) {
        // Оболочка завершилась (exit, Ctrl+D): вкладка закрывается, как в JetBrains.
        guard let id = sessions.first(where: { $0.value === source })?.key,
              let terminal = sessions.removeValue(forKey: id)
        else { return }
        let hadFocus = hasKeyboardFocus
        terminal.removeFromSuperview()
        tabs.close(id)
        update()
        if hadFocus { focusTerminal() }
    }

    public func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {}
    public func setTerminalTitle(source: LocalProcessTerminalView, title: String) {}
    public func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
}
