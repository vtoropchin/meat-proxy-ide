import AppKit
import Core

extension PanelDescriptor {
    /// Панель коммита (слева, вместо заглушки `.commit`). История сообщений хранится
    /// по проекту в `historyStore` (реализация — в Main).
    public static func commitPanel(historyStore: any CommitMessageHistoryStore) -> PanelDescriptor {
        PanelDescriptor(id: .commit, title: "Commit", zone: .left, order: 200, symbol: "checkmark.circle") { context in
            let view = CommitPanelView(
                workflow: CommitWorkflow(repository: context.repository, historyStore: historyStore))
            CommitPanels.register(view, for: context)
            return view
        }
    }
}

/// Панели коммита открытых окон: команды меню находят панель своего окна.
@MainActor
enum CommitPanels {
    private final class WeakPanel {
        weak var view: CommitPanelView?
        init(_ view: CommitPanelView) { self.view = view }
    }

    private static var panels: [ObjectIdentifier: WeakPanel] = [:]

    static func register(_ view: CommitPanelView, for context: ProjectContext) {
        panels = panels.filter { $0.value.view != nil }
        panels[ObjectIdentifier(context)] = WeakPanel(view)
    }

    static func panel(for context: ProjectContext) -> CommitPanelView? {
        panels[ObjectIdentifier(context)]?.view
    }
}

/// Команды коммита в меню Git: ⌘K — Commit (открыть панель, фокус в сообщение),
/// ⌥⌘K — Commit and Push. Действия идут по цепочке ответчиков к окну проекта.
@MainActor
public enum CommitCommands {
    /// Добавить пункты в меню Git главного меню (создаётся, если его нет).
    public static func installMenuItems(in mainMenu: NSMenu) {
        let gitMenu: NSMenu
        if let existing = mainMenu.item(withTitle: "Git")?.submenu {
            gitMenu = existing
        } else {
            gitMenu = NSMenu(title: "Git")
            let host = NSMenuItem(title: "Git", action: nil, keyEquivalent: "")
            host.submenu = gitMenu
            // Перед меню Window, если оно есть.
            let windowIndex = mainMenu.items.firstIndex { $0.submenu === NSApp.windowsMenu }
            mainMenu.insertItem(host, at: windowIndex ?? mainMenu.items.count)
        }
        let commit = NSMenuItem(
            title: "Commit…", action: #selector(MainWindowController.showCommitPanel(_:)), keyEquivalent: "k")
        commit.keyEquivalentModifierMask = .command
        let commitAndPush = NSMenuItem(
            title: "Commit and Push…", action: #selector(MainWindowController.commitAndPush(_:)), keyEquivalent: "k")
        commitAndPush.keyEquivalentModifierMask = [.command, .option]
        gitMenu.insertItem(commit, at: 0)
        gitMenu.insertItem(commitAndPush, at: 1)
        if gitMenu.items.count > 2 { gitMenu.insertItem(.separator(), at: 2) }
    }
}

extension MainWindowController {
    /// ⌘K: открыть панель коммита и перевести фокус в сообщение.
    @objc public func showCommitPanel(_ sender: Any?) {
        withCommitPanel { $0.focusMessage() }
    }

    /// ⌥⌘K: Commit and Push выбранного; не готово — открыть панель с фокусом в сообщении.
    @objc public func commitAndPush(_ sender: Any?) {
        withCommitPanel { $0.performCommit(push: true) }
    }

    /// Показать панель и выполнить действие, когда она в окне: раскладка применяет
    /// `showPanel` на следующем ходу главного актора, поэтому действие идёт задачей после неё.
    private func withCommitPanel(_ action: @escaping @MainActor (CommitPanelView) -> Void) {
        let context = self.context
        showPanel(.commit)
        Task { @MainActor in
            guard let panel = CommitPanels.panel(for: context) else { return }
            action(panel)
        }
    }
}
