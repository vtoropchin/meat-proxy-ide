import AppKit
import Core
import SwiftUI

/// Окно «Push Commits to <проект>»: отдельное окно (не лист и не модальное), одно на окно проекта.
/// Повторный вызов поднимает его и перечитывает коммиты; окно закрывается вместе с окном проекта.
@MainActor
public enum PushWindows {
    private static var windows: [ObjectIdentifier: PushWindowController] = [:]

    /// Показать окно Push окна проекта `context`. Успешный push закрывает окно и пишет сообщение
    /// в статус-бар (`BranchesModel.post(notice:)`). Папка без git — окна нет.
    public static func show(in context: ProjectContext, projectWindow: NSWindow?) {
        guard let repository = context.repository else { return }
        // Окна ушедших проектов: их контекст освобождён, а адрес мог достаться новому.
        for (key, controller) in windows where controller.context == nil {
            windows[key] = nil
            controller.close()
        }
        let key = ObjectIdentifier(context)
        if let existing = windows[key], existing.context === context {
            existing.present()
            Task { await existing.model.reload() }
            return
        }
        let controller = PushWindowController(
            context: context, repository: repository, projectWindow: projectWindow
        ) { [weak context] in
            guard let context else { return }
            let key = ObjectIdentifier(context)
            guard windows[key]?.context === context else { return }
            windows[key] = nil
        }
        windows[key] = controller
        controller.present()
        controller.start()
    }

    /// Открытое окно Push окна проекта (для тестов).
    static func controller(for context: ProjectContext) -> PushWindowController? {
        windows[ObjectIdentifier(context)]
    }
}

/// Окно с Esc = закрыть (окно Push и его окно диффа): нажатие Esc — `cancelOperation`, вложенного цикла событий нет.
final class PushWindow: NSWindow {
    override func cancelOperation(_ sender: Any?) {
        close()
    }
}

@MainActor
final class PushWindowController: NSWindowController, NSWindowDelegate {
    let model: PushDialogModel
    private(set) weak var context: ProjectContext?
    private let onClose: () -> Void
    private var projectWindowObserver: (any NSObjectProtocol)?
    private var diffWindow: PushDiffWindowController?

    init(
        context: ProjectContext, repository: Repository, projectWindow: NSWindow?,
        onClose: @escaping () -> Void
    ) {
        let controllerBox = ControllerBox()
        model = PushDialogModel(
            repository: repository, projectName: context.project.name, settings: context.pushSettings,
            fileListMode: context.commitFileListMode
        ) { [weak context, controllerBox] notice in
            context?.branches?.post(notice: notice)
            controllerBox.controller?.close()
        }
        self.context = context
        self.onClose = onClose
        let window = PushWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1000, height: 640),
            styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.tabbingMode = .disallowed
        window.backgroundColor = .theme(.windowBackground)
        window.title = Self.title(projectName: context.project.name)
        window.contentMinSize = NSSize(width: 760, height: 420)
        let frameName = "pushCommits:\(context.project.path)"
        let needsCentering = !window.setFrameUsingName(frameName)
        window.setFrameAutosaveName(frameName)
        super.init(window: window)
        controllerBox.controller = self
        window.delegate = self
        window.contentView = NSHostingView(
            rootView: PushDialogView(
                model: model,
                openFile: { [weak self] path in self?.openDiff(path) },
                forcePush: { [weak self] in self?.askForcePush() },
                cancel: { [weak self] in self?.close() }))
        if needsCentering { window.center() }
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

    /// Хранит контроллер для замыкания модели, которое создаётся до `super.init`.
    @MainActor private final class ControllerBox {
        weak var controller: PushWindowController?
    }

    /// «Push Commits to <проект>».
    static func title(projectName: String) -> String {
        String(localized: "Push Commits to \(projectName)", table: "UIGit", comment: "Push window title; argument is the project name")
    }

    func present() {
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
    }

    /// Первое чтение коммитов; окно уже на экране.
    func start() {
        Task { await model.load() }
    }

    // MARK: Force Push

    /// Подтверждение листом окна, затем push с `--force-with-lease`.
    func askForcePush() {
        guard model.canForcePush, let window else { return }
        let alert = Self.makeForcePushAlert(destination: model.destination)
        let model = model
        alert.beginSheetModal(for: window) { response in
            guard response == .alertFirstButtonReturn else { return }
            Task { @MainActor in await model.push(force: true) }
        }
    }

    /// Диалог без показа: тексты и кнопки проверяются тестами. Первая кнопка — Force Push.
    static func makeForcePushAlert(destination: String) -> NSAlert {
        let alert = NSAlert()
        alert.alertStyle = .critical
        alert.messageText = String(localized: "Force push to \(destination)?", table: "UIGit", comment: "Alert title; argument is the remote branch")
        alert.informativeText = String(
            localized: "Commits on the remote branch that are not in your local branch will be overwritten. The push is rejected if the remote branch changed since your last fetch (--force-with-lease).",
            table: "UIGit", comment: "Force push alert text")
        let force = alert.addButton(withTitle: String(localized: "Force Push", table: "UIGit", comment: "Alert button"))
        force.hasDestructiveAction = true
        alert.addButton(withTitle: String(localized: "Cancel", table: "UIGit", comment: "Button"))
        return alert
    }

    // MARK: Дифф

    /// Двойной щелчок или Enter по файлу: дифф в отдельном окне, F7 / ⇧F7 ходят по файлам списка.
    func openDiff(_ path: RepoPath) {
        guard let source = model.diffSource(for: path), let context else { return }
        let diff = diffWindow ?? PushDiffWindowController(model: model, context: context, pushWindow: window)
        diffWindow = diff
        diff.show(source)
    }

    func windowDidBecomeKey(_ notification: Notification) {
        // Ссылки могли измениться под окном (fetch в другом окне, новый коммит).
        Task { await model.reload() }
    }

    func windowWillClose(_ notification: Notification) {
        if let projectWindowObserver { NotificationCenter.default.removeObserver(projectWindowObserver) }
        projectWindowObserver = nil
        diffWindow?.close()
        diffWindow = nil
        onClose()
    }

    /// Окно диффа, если открыто (тесты).
    var openDiffWindow: PushDiffWindowController? { diffWindow }
}

/// Дифф файла из окна Push (коммит или вся ветка) в отдельном окне, только просмотр.
/// Вьюер — общий `DiffViewerController`; соседи для F7 / ⇧F7 — файлы списка окна Push в порядке показа.
@MainActor
final class PushDiffWindowController: NSWindowController, NSWindowDelegate {
    let viewer: DiffViewerController
    private let model: PushDialogModel
    private var needsCentering = true

    init(model: PushDialogModel, context: ProjectContext, pushWindow: NSWindow?) {
        self.model = model
        viewer = DiffViewerController(reader: model.repository.reader)
        let window = PushWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1100, height: 720),
            styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.tabbingMode = .disallowed
        window.backgroundColor = .theme(.windowBackground)
        window.contentView = viewer.view
        viewer.view.sourceJump = context.diffSourceJump
        super.init(window: window)
        window.delegate = self
        // Соседи различаются по имени файла, как и раньше в этом окне.
        viewer.view.fileNavigation = DiffFileNavigation(
            neighbor: { [weak self] direction in self?.neighbor(direction) },
            identity: { $0.fileName },
            open: { [weak self] next in
                guard let self, let source = self.model.diffSource(for: next) else { return }
                self.model.files.selectFile(next)
                self.show(source)
            })
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func show(_ source: DiffSource) {
        window?.title = String(localized: "Diff: \(source.path.rawValue)", table: "UIWorkspace", comment: "Window title; %@ is a file path")
        viewer.show(source)
        if needsCentering {
            window?.center()
            needsCentering = false
        }
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
    }

    private func neighbor(_ direction: DiffStepDirection) -> RepoPath? {
        guard let current = viewer.source?.path else { return nil }
        return model.files.neighbor(of: current, direction: direction)
    }
}
