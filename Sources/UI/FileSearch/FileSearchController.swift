import AppKit
import Core
import SwiftUI

extension CommandID {
    /// Go to File (⇧⌘O): попап поиска файлов, как ⇧⇧.
    public static let goToFile: CommandID = "goToFile"
}

/// Поиск файлов в окнах проекта: команды Search Everywhere (⇧⇧), Go to File (⇧⌘O) и
/// Recent Files (⌘E) и их попапы. У каждого окна свой попап и своя модель — список файлов
/// окна сохраняется между показами и перечитывается при каждом показе.
///
/// Адаптеры собираются в Main: `listing` — список файлов проекта окна (git ls-files),
/// `store` — недавние файлы по проекту. Найденный файл открывается через
/// `ProjectContext.openFile` окна.
@MainActor
public final class FileSearchController {
    private let listing: @MainActor (ProjectContext) -> any ProjectFileListing
    private let store: any RecentFilesStoring
    private var popups: [ObjectIdentifier: FileSearchPopup] = [:]
    private var closeObservers: [ObjectIdentifier: any NSObjectProtocol] = [:]

    public init(
        listing: @escaping @MainActor (ProjectContext) -> any ProjectFileListing, store: any RecentFilesStoring
    ) {
        self.listing = listing
        self.store = store
    }

    /// Команды поиска: заменяют заглушки Search Everywhere и Recent Files и добавляют Go to File.
    /// Команды держат контроллер сильно: он живёт, пока жив реестр команд.
    public var commands: [Command] {
        [
            command(.searchEverywhere, String(localized: "Search Everywhere", table: "UIWorkspace", comment: "Menu command"), order: 100, mode: .files),
            command(.goToFile, String(localized: "Go to File…", table: "UIWorkspace", comment: "Menu command"), order: 150, mode: .files, shortcut: .stroke("o", [.command, .shift])),
            command(.recentFiles, String(localized: "Recent Files", table: "UIWorkspace", comment: "Menu command"), order: 200, mode: .recentFiles),
        ]
    }

    private func command(
        _ id: CommandID, _ title: String, order: Int, mode: FileSearchModel.Mode, shortcut: Shortcut? = nil
    ) -> Command {
        Command(
            id: id, title: title, menu: MenuPlacement(.navigate, group: 0, order: order), shortcut: shortcut,
            isEnabled: { self.targetWindow($0) != nil },
            perform: { context in self.targetWindow(context).map { self.show(mode, in: $0) } })
    }

    /// Окно, для которого выполняется команда: ключевое окно проекта, а если в фокусе попап
    /// поиска — окно этого попапа (⌘E в открытом попапе переключает его на недавние файлы).
    func targetWindow(_ context: CommandContext) -> MainWindowController? {
        context.projectWindow ?? popups.values.first(where: \.isVisible)?.owner
    }

    /// Показать попап окна в режиме `mode`; уже открытый попап переключается на этот режим.
    public func show(_ mode: FileSearchModel.Mode, in window: MainWindowController) {
        popup(for: window).show(mode)
    }

    /// Модель попапа окна (создаётся при первом обращении).
    func model(for window: MainWindowController) -> FileSearchModel {
        popup(for: window).model
    }

    func popup(for window: MainWindowController) -> FileSearchPopup {
        let key = ObjectIdentifier(window)
        if let popup = popups[key] { return popup }
        let context = window.context
        let model = FileSearchModel(root: context.root, listing: listing(context), store: store)
        let popup = FileSearchPopup(model: model, owner: window) { [weak context] path in
            context?.openFile(path)
        }
        popups[key] = popup
        if let projectWindow = window.window {
            // Попап живёт, пока открыто окно проекта.
            closeObservers[key] = NotificationCenter.default.addObserver(
                forName: NSWindow.willCloseNotification, object: projectWindow, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.forget(key) }
            }
        }
        return popup
    }

    private func forget(_ key: ObjectIdentifier) {
        popups.removeValue(forKey: key)?.close()
        if let observer = closeObservers.removeValue(forKey: key) {
            NotificationCenter.default.removeObserver(observer)
        }
    }
}

/// Плавающая панель попапа над окном проекта. Закрывается по Esc, по выбору файла и при
/// потере фокуса.
@MainActor
final class FileSearchPopup: NSObject, NSWindowDelegate {
    let model: FileSearchModel
    private(set) weak var owner: MainWindowController?
    private let openFile: @MainActor (RepoPath) -> Void
    private var panel: FileSearchPanel?
    private var reloadTask: Task<Void, Never>?

    init(model: FileSearchModel, owner: MainWindowController, openFile: @escaping @MainActor (RepoPath) -> Void) {
        self.model = model
        self.owner = owner
        self.openFile = openFile
    }

    var isVisible: Bool { panel?.isVisible ?? false }

    func show(_ mode: FileSearchModel.Mode) {
        let wasVisible = isVisible
        model.mode = mode
        if !wasVisible {
            model.query = ""
            reloadTask?.cancel()
            reloadTask = Task { await model.reload() }
        }
        let panel = self.panel ?? makePanel()
        self.panel = panel
        guard let parent = owner?.window else { return }
        if panel.parent == nil { parent.addChildWindow(panel, ordered: .above) }
        position(panel, over: parent)
        panel.makeKeyAndOrderFront(nil)
    }

    func close() {
        reloadTask?.cancel()
        guard let panel, panel.isVisible || panel.parent != nil else { return }
        panel.parent?.removeChildWindow(panel)
        panel.orderOut(nil)
    }

    func open(_ match: FileMatch) {
        guard let path = model.open(match) else { return }
        close()
        owner?.window?.makeKeyAndOrderFront(nil)
        openFile(path)
    }

    private func makePanel() -> FileSearchPanel {
        let view = FileSearchView(
            model: model, onOpen: { [weak self] match in self?.open(match) }, onClose: { [weak self] in self?.close() })
        let hosting = NSHostingView(rootView: view)
        let panel = FileSearchPanel(
            contentRect: NSRect(origin: .zero, size: hosting.fittingSize),
            styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: true)
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isMovableByWindowBackground = true
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = true
        panel.contentView = hosting
        panel.delegate = self
        panel.onCancel = { [weak self] in self?.close() }
        return panel
    }

    /// По центру окна по горизонтали, в верхней части — как попапы JetBrains.
    private func position(_ panel: NSPanel, over parent: NSWindow) {
        let frame = parent.frame
        let size = panel.frame.size
        let origin = NSPoint(
            x: frame.midX - size.width / 2,
            y: frame.maxY - size.height - min(120, max(frame.height - size.height, 0) / 3))
        panel.setFrameOrigin(origin)
    }

    func windowDidResignKey(_ notification: Notification) {
        close()
    }
}

/// Панель попапа: принимает фокус клавиатуры (поле запроса), Esc закрывает.
final class FileSearchPanel: NSPanel {
    var onCancel: (() -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) {
        onCancel?()
    }
}
