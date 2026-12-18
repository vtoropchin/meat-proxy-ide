import AppKit
import Core

extension PanelDescriptor {
    /// Панель коммита (слева, вместо заглушки `.commit`). История сообщений хранится
    /// по проекту в `historyStore` (реализация — в Main).
    public static func commitPanel(historyStore: any CommitMessageHistoryStore) -> PanelDescriptor {
        PanelDescriptor(id: .commit, title: String(localized: "Commit", table: "UIGit", comment: "Tool window title"), zone: .left, order: 200, icon: .octicon(.gitCommit)) { context in
            guard let repository = context.repository else { return NSView() }
            let editor = context.editor
            let view = CommitPanelView(
                workflow: CommitWorkflow(
                    repository: repository, historyStore: historyStore,
                    saveOpenFiles: { await editor.saveAllFailures() }),
                sourceJump: context.diffSourceJump)
            view.onPushRequested = { [weak context] in
                guard let branches = context?.branches else { return }
                Task { if await !branches.push() { NSSound.beep() } }
            }
            CommitPanels.register(view, for: context)
            return view
        }
        .requiringRepository()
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

extension MainWindowController {
    /// ⌘K: открыть панель коммита и перевести фокус в сообщение.
    @objc public func showCommitPanel(_ sender: Any?) {
        withCommitPanel {
            $0.focusMessage()
            $0.saveAndRefresh()
        }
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
