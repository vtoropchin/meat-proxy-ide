import AppKit
import Core

// Show Diff (⌘D) и Rollback (⌥⌘Z): команды меню Git идут по цепочке ответчиков к активной
// панели — панели коммита, дереву проекта или вкладке редактора. Панель сама решает, к
// какому файлу относится команда, и делает пункт недоступным, если выбранного изменения нет.

/// Действия над изменениями выбранных файлов, которые понимают панели.
@MainActor
@objc protocol ChangeActions {
    /// ⌘D: дифф выбранного файла (рабочее дерево против HEAD).
    @objc func showDiff(_ sender: Any?)
    /// ⌥⌘Z: вернуть выбранные файлы к HEAD после подтверждения.
    @objc func rollbackSelected(_ sender: Any?)
}

/// Переход из диффа в файл: действие цепочки ответчиков, его понимает diff-вьюер
/// (`DiffViewerView.jumpToSource(_:)`); без вьюера в цепочке пункт меню недоступен.
@MainActor
@objc protocol DiffSourceActions {
    /// F4: открыть файл рабочего дерева на строке, соответствующей месту в диффе.
    @objc func jumpToSource(_ sender: Any?)
}

extension CommandID {
    /// Navigate ▸ Jump to Source (F4) в diff-вьюере.
    public static let diffJumpToSource: CommandID = "diffJumpToSource"
}

extension Command {
    /// Команды Show Diff и Rollback для слота «Diff» `AppCommands`; заменяют заглушки по ID.
    public static var changeCommands: [Command] {
        [
            Command(
                spec: CommandSpec(
                    id: .diffJumpToSource, title: String(localized: "Jump to Source", table: "UIWorkspace", comment: "Menu command"), menu: MenuPlacement(.navigate, group: 1, order: 200),
                    defaultShortcut: .stroke(.function(4), [])),
                action: .responder(#selector(DiffSourceActions.jumpToSource(_:)))),
            .responder(.showDiff, String(localized: "Show Diff", table: "UIWorkspace", comment: "Menu command"), MenuPlacement(.git, group: 1, order: 100), #selector(ChangeActions.showDiff(_:))),
            .responder(
                .rollback, String(localized: "Rollback…", table: "UIWorkspace", comment: "Menu command"), MenuPlacement(.git, group: 1, order: 200),
                #selector(ChangeActions.rollbackSelected(_:))),
        ]
    }
}

/// Дифф изменений рабочего дерева в отдельном окне, одно на окно проекта: для дерева проекта и
/// редактора (у панели коммита своё окно с флажками строк; дифф файла коммита из лога — вкладка
/// центральной области). Вьюер — общий `DiffViewerController`; окно закрывается вместе с окном
/// проекта.
@MainActor
public enum ChangeDiffWindows {
    private static var windows: [ObjectIdentifier: ChangeDiffWindowController] = [:]

    /// Источник диффа файла по статусу репозитория; `nil` — у файла нет локальных изменений.
    public static func source(for path: RepoPath, in status: WorkingTreeStatus?) -> DiffSource? {
        guard let entry = status?.entries.first(where: { $0.path == path }), entry.kind != .ignored, !entry.isConflicted
        else { return nil }
        return entry.kind == .untracked ? .untracked(path) : .workingTree(path)
    }

    /// Показать дифф файла окна проекта. Возвращает `false`, если у файла нет изменений.
    /// Окно диффа закрывается вместе с окном проекта `projectWindow`.
    @discardableResult
    public static func show(_ path: RepoPath, in context: ProjectContext, projectWindow: NSWindow?) -> Bool {
        guard context.repository != nil, let source = source(for: path, in: context.repository?.status)
        else { return false }
        show(source, in: context, projectWindow: projectWindow)
        return true
    }

    private static func show(_ source: DiffSource, in context: ProjectContext, projectWindow: NSWindow?) {
        guard let reader = context.repository?.reader else { return }
        // Окна ушедших проектов: их контекст освобождён, а адрес мог достаться новому.
        for (key, controller) in windows where controller.context == nil {
            windows[key] = nil
            controller.close()
        }
        let key = ObjectIdentifier(context)
        let controller: ChangeDiffWindowController
        if let existing = windows[key], existing.context === context {
            controller = existing
        } else {
            controller = ChangeDiffWindowController(context: context, reader: reader, projectWindow: projectWindow) {
                [weak context] in
                guard let context else { return }
                let key = ObjectIdentifier(context)
                guard windows[key]?.context === context else { return }
                windows[key] = nil
            }
            windows[key] = controller
        }
        controller.show(source)
    }

    /// Окно диффа окна проекта, если открыто (для тестов и обновления).
    static func controller(for context: ProjectContext) -> ChangeDiffWindowController? {
        windows[ObjectIdentifier(context)]
    }
}

@MainActor
final class ChangeDiffWindowController: NSWindowController, NSWindowDelegate {
    let viewer: DiffViewerController
    private(set) weak var context: ProjectContext?
    private let onClose: () -> Void
    private var projectWindowObserver: (any NSObjectProtocol)?
    /// Сохранённой рамки нет: первый показ — по центру, дальше рамка пользователя.
    private var needsCentering: Bool

    init(
        context: ProjectContext, reader: any DiffReading, projectWindow: NSWindow?, onClose: @escaping () -> Void
    ) {
        viewer = DiffViewerController(reader: reader)
        self.context = context
        self.onClose = onClose
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1100, height: 720),
            styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.tabbingMode = .disallowed
        window.backgroundColor = .theme(.windowBackground)
        window.contentView = viewer.view
        viewer.view.sourceJump = context.diffSourceJump
        // Рамка пользователя сохраняется между запусками.
        let frameName = "changeDiff:\(context.project.path)"
        needsCentering = !window.setFrameUsingName(frameName)
        window.setFrameAutosaveName(frameName)
        super.init(window: window)
        window.delegate = self
        viewer.view.fileNavigation = DiffFileNavigation(
            neighborName: { [weak self] direction in self?.neighbor(direction)?.path.fileName },
            open: { [weak self] direction in
                guard let self, let next = self.neighbor(direction) else { return }
                self.show(next)
            })
        if let projectWindow {
            projectWindowObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.willCloseNotification, object: projectWindow, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.close() }
            }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func show(_ source: DiffSource) {
        window?.title = Self.title(for: source)
        viewer.show(source)
        if needsCentering {
            window?.center()
            needsCentering = false
        }
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
    }

    /// Соседний файл с локальными изменениями (по алфавиту пути): списка на экране у окна нет,
    /// порядок — стабильный порядок путей.
    private func neighbor(_ direction: DiffStepDirection) -> DiffSource? {
        guard let context, let current = viewer.source?.path else { return nil }
        let status = context.repository?.status
        let paths = Set(status?.entries.map(\.path) ?? []).filter {
            ChangeDiffWindows.source(for: $0, in: status) != nil
        }.sorted()
        guard let path = DiffFileStepping.neighbor(of: current, in: paths, direction: direction) else { return nil }
        return ChangeDiffWindows.source(for: path, in: status)
    }

    static func title(for source: DiffSource) -> String {
        String(localized: "Diff: \(source.path.rawValue)", table: "UIWorkspace", comment: "Window title; %@ is a file path")
    }

    func windowWillClose(_ notification: Notification) {
        if let projectWindowObserver { NotificationCenter.default.removeObserver(projectWindowObserver) }
        projectWindowObserver = nil
        onClose()
    }
}

/// Подтверждение Rollback: список файлов, кнопки Rollback и Cancel.
@MainActor
public enum RollbackConfirmation {
    /// Текст диалога: до `limit` файлов списком, остальные — числом.
    static func message(for paths: [RepoPath], limit: Int = 10) -> (title: String, details: String) {
        let title = paths.count == 1 ? String(localized: "Rollback \(paths[0].fileName)?", table: "UIWorkspace", comment: "Alert title; %@ is a file name") : String(localized: "Rollback \(paths.count) files?", table: "UIWorkspace", comment: "Alert title; number of files")
        var lines = paths.prefix(limit).map(\.rawValue)
        if paths.count > limit { lines.append(String(localized: "…and \(paths.count - limit) more", table: "UIWorkspace", comment: "Last line of a truncated file list")) }
        let details = lines.joined(separator: "\n")
            + "\n\n" + String(localized: "Local changes will be lost: files return to the last commit. Unversioned files are not touched.", table: "UIWorkspace", comment: "Rollback alert text")
        return (title, details)
    }

    /// Спросить листом окна (без окна — модально). `true` — пользователь нажал Rollback.
    public static func ask(_ paths: [RepoPath], in window: NSWindow?) async -> Bool {
        let text = message(for: paths)
        let alert = NSAlert()
        alert.messageText = text.title
        alert.informativeText = text.details
        alert.alertStyle = .warning
        alert.addButton(withTitle: String(localized: "Rollback", table: "UIWorkspace", comment: "Alert button"))
        alert.addButton(withTitle: String(localized: "Cancel", table: "UIWorkspace", comment: "Button"))
        guard let window else { return alert.runModal() == .alertFirstButtonReturn }
        return await withCheckedContinuation { continuation in
            alert.beginSheetModal(for: window) { response in
                continuation.resume(returning: response == .alertFirstButtonReturn)
            }
        }
    }

    /// Rollback путей окна проекта с подтверждением; ошибка git — в диалоге.
    public static func rollback(
        _ paths: [RepoPath], in context: ProjectContext, window: NSWindow?,
        confirm: @escaping @MainActor ([RepoPath], NSWindow?) async -> Bool = ask
    ) async {
        guard let repository = context.repository else { return }
        do {
            try await RollbackChanges.run(paths, in: repository) { await confirm($0, window) }
        } catch {
            let alert = NSAlert()
            alert.messageText = String(localized: "Rollback failed", table: "UIWorkspace", comment: "Alert title")
            alert.informativeText = String(describing: error)
            if let window { await alert.beginSheetModal(for: window) } else { alert.runModal() }
        }
    }
}
