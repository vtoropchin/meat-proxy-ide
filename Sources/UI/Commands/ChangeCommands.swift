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

extension Command {
    /// Команды Show Diff и Rollback для слота «Diff» `AppCommands`; заменяют заглушки по ID.
    public static var changeCommands: [Command] {
        [
            .responder(.showDiff, "Show Diff", MenuPlacement(.git, group: 1, order: 100), #selector(ChangeActions.showDiff(_:))),
            .responder(
                .rollback, "Rollback…", MenuPlacement(.git, group: 1, order: 200),
                #selector(ChangeActions.rollbackSelected(_:))),
        ]
    }
}

/// Дифф файла в отдельном окне. Окна двух видов (`DiffWindowKind`), по одному каждого на окно
/// проекта: изменения рабочего дерева — для дерева проекта и редактора (у панели коммита своё
/// окно с флажками строк), файл коммита — для лога. Вьюер — общий `DiffViewerController`;
/// окно закрывается вместе с окном проекта.
@MainActor
public enum ChangeDiffWindows {
    private struct Key: Hashable {
        let context: ObjectIdentifier
        let kind: DiffWindowKind
    }

    private static var windows: [Key: ChangeDiffWindowController] = [:]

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
        guard let source = source(for: path, in: context.repository.status) else { return false }
        show(source, kind: .changes, in: context, projectWindow: projectWindow)
        return true
    }

    /// Показать дифф файла `path` в коммите `commit` (только просмотр). Окно при открытии
    /// занимает видимую область экрана окна проекта; повторный вызов меняет файл и выводит
    /// окно вперёд.
    public static func showCommitFile(
        _ commit: ObjectID, _ path: RepoPath, in context: ProjectContext, projectWindow: NSWindow?
    ) {
        show(.commit(commit, path), kind: .commit, in: context, projectWindow: projectWindow)
    }

    private static func show(
        _ source: DiffSource, kind: DiffWindowKind, in context: ProjectContext, projectWindow: NSWindow?
    ) {
        // Окна ушедших проектов: их контекст освобождён, а адрес мог достаться новому.
        for (key, controller) in windows where controller.context == nil {
            windows[key] = nil
            controller.close()
        }
        let key = Key(context: ObjectIdentifier(context), kind: kind)
        let controller: ChangeDiffWindowController
        if let existing = windows[key], existing.context === context {
            controller = existing
        } else {
            controller = ChangeDiffWindowController(context: context, kind: kind, projectWindow: projectWindow) {
                [weak context] in
                guard let context else { return }
                let key = Key(context: ObjectIdentifier(context), kind: kind)
                guard windows[key]?.context === context else { return }
                windows[key] = nil
            }
            windows[key] = controller
        }
        controller.show(source)
    }

    /// Окно диффа окна проекта, если открыто (для тестов и обновления).
    static func controller(for context: ProjectContext, kind: DiffWindowKind = .changes) -> ChangeDiffWindowController? {
        windows[Key(context: ObjectIdentifier(context), kind: kind)]
    }
}

/// Вид окна диффа: от него зависят начальная рамка и сохранение рамки.
enum DiffWindowKind: Hashable {
    /// Изменения рабочего дерева: рамка пользователя сохраняется между запусками.
    case changes
    /// Файл коммита из лога: при открытии — на всю видимую область экрана окна проекта.
    case commit
}

@MainActor
final class ChangeDiffWindowController: NSWindowController, NSWindowDelegate {
    let viewer: DiffViewerController
    private let kind: DiffWindowKind
    private(set) weak var context: ProjectContext?
    private weak var projectWindow: NSWindow?
    private let onClose: () -> Void
    private var projectWindowObserver: (any NSObjectProtocol)?
    /// Сохранённой рамки нет: первый показ — по центру, дальше рамка пользователя.
    private var needsCentering: Bool

    init(context: ProjectContext, kind: DiffWindowKind, projectWindow: NSWindow?, onClose: @escaping () -> Void) {
        viewer = DiffViewerController(reader: context.repository.reader)
        self.kind = kind
        self.context = context
        self.projectWindow = projectWindow
        self.onClose = onClose
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1100, height: 720),
            styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.tabbingMode = .disallowed
        window.backgroundColor = .theme(.windowBackground)
        window.contentView = viewer.view
        switch kind {
        case .changes:
            let frameName = "changeDiff:\(context.project.path)"
            needsCentering = !window.setFrameUsingName(frameName)
            window.setFrameAutosaveName(frameName)
        case .commit:
            needsCentering = false
        }
        super.init(window: window)
        window.delegate = self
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
        placeOnProjectScreen()
        if needsCentering {
            window?.center()
            needsCentering = false
        }
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
    }

    /// Окно файла коммита: при открытии и после переезда окна проекта на другой экран —
    /// на всю видимую область экрана окна проекта. Рамку, заданную пользователем на том же
    /// экране, повторный показ не сбрасывает.
    private func placeOnProjectScreen() {
        guard kind == .commit, let window, let screen = projectWindow?.screen ?? NSScreen.main else { return }
        if !window.isVisible || window.screen != screen {
            window.setFrame(screen.visibleFrame, display: false)
        }
    }

    static func title(for source: DiffSource) -> String {
        if case .commit(let id, let path) = source { return "\(path.rawValue) — \(id.short())" }
        return "Diff: \(source.path.rawValue)"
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
        let title = paths.count == 1 ? "Rollback \(paths[0].fileName)?" : "Rollback \(paths.count) files?"
        var lines = paths.prefix(limit).map(\.rawValue)
        if paths.count > limit { lines.append("…and \(paths.count - limit) more") }
        let details = lines.joined(separator: "\n")
            + "\n\nLocal changes will be lost: files return to the last commit. Unversioned files are not touched."
        return (title, details)
    }

    /// Спросить листом окна (без окна — модально). `true` — пользователь нажал Rollback.
    public static func ask(_ paths: [RepoPath], in window: NSWindow?) async -> Bool {
        let text = message(for: paths)
        let alert = NSAlert()
        alert.messageText = text.title
        alert.informativeText = text.details
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Rollback")
        alert.addButton(withTitle: "Cancel")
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
        do {
            try await RollbackChanges.run(paths, in: context.repository) { await confirm($0, window) }
        } catch {
            let alert = NSAlert()
            alert.messageText = "Rollback failed"
            alert.informativeText = String(describing: error)
            if let window { await alert.beginSheetModal(for: window) } else { alert.runModal() }
        }
    }
}
