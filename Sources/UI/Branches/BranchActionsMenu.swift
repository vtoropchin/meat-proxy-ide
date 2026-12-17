import AppKit
import Core
import SwiftUI

/// Пункт меню действий над веткой: действие модели или переход попапа в форму.
enum BranchMenuCommand {
    case perform(BranchesPopoverAction)
    case show(BranchesPopoverMode)
}

/// Пункт меню действий над веткой; `nil` в списке — разделитель.
struct BranchMenuItem {
    let title: String
    let command: BranchMenuCommand

    /// Меню ветки `entry` (как в JetBrains) при текущей ветке `current`.
    static func items(for entry: BranchEntry, current: String?) -> [BranchMenuItem?] {
        var items: [BranchMenuItem?] = []
        if !entry.isCurrent {
            items.append(BranchMenuItem(title: String(localized: "Checkout", table: "UIGit", comment: "Branch menu item"), command: .perform(.checkout(entry))))
        }
        items.append(BranchMenuItem(title: String(localized: "New Branch from '\(entry.name)'…", table: "UIGit", comment: "Branch menu item; argument is the branch name"), command: .show(.newBranch(startPoint: entry))))
        if !entry.isCurrent, let current {
            items.append(nil)
            items.append(BranchMenuItem(title: String(localized: "Merge '\(entry.name)' into '\(current)'", table: "UIGit", comment: "Branch menu item: merge the first branch into the current one"), command: .perform(.merge(entry))))
            items.append(BranchMenuItem(title: String(localized: "Rebase '\(current)' onto '\(entry.name)'", table: "UIGit", comment: "Branch menu item: rebase the current branch onto the second one"), command: .perform(.rebase(entry))))
        }
        items.append(nil)
        if entry.kind == .local {
            items.append(BranchMenuItem(title: String(localized: "Rename…", table: "UIGit", comment: "Branch menu item"), command: .show(.rename(entry))))
        }
        if !entry.isCurrent {
            items.append(BranchMenuItem(title: String(localized: "Delete…", table: "UIGit", comment: "Branch menu item"), command: .show(.confirmDelete(entry))))
        }
        if case .some(.none) = items.last { items.removeLast() }
        return items
    }

    /// Нативное меню: клавиатура (стрелки, Enter, Esc) работает внутри него системно.
    @MainActor
    static func menu(_ items: [BranchMenuItem?], run: @escaping (BranchMenuCommand) -> Void) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        for item in items {
            guard let item else {
                menu.addItem(.separator())
                continue
            }
            menu.addItem(ClosureMenuItem(title: item.title) { run(item.command) })
        }
        return menu
    }
}

/// Пункт `NSMenu`, выполняющий замыкание.
final class ClosureMenuItem: NSMenuItem {
    private let handler: () -> Void

    init(title: String, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(invoke), keyEquivalent: "")
        target = self
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    @objc private func invoke() { handler() }
}

/// Представления строк попапа веток по `BranchEntry.id`: от них открывается меню действий
/// (по клику и по Enter). Ленивый список переиспользует представления строк и выгружает их из
/// окна, поэтому якорь строки — представление, которое показывает её сейчас, и лучше то, что в окне.
@MainActor
final class BranchRowAnchors {
    /// Строка, которую показывает представление сейчас (последняя регистрация).
    private var rows: [ObjectIdentifier: (id: String, view: WeakView)] = [:]

    func register(_ view: NSView, for id: String) {
        rows = rows.filter { $0.value.view.view != nil }
        rows[ObjectIdentifier(view)] = (id, WeakView(view: view))
    }

    func view(for id: String) -> NSView? {
        let views = rows.values.filter { $0.id == id }.compactMap(\.view.view)
        return views.first { $0.window != nil } ?? views.first
    }

    private struct WeakView {
        weak var view: NSView?
    }
}

/// Пустое представление-якорь под строкой ветки.
struct BranchRowAnchor: NSViewRepresentable {
    let id: String
    let anchors: BranchRowAnchors

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        anchors.register(view, for: id)
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        anchors.register(view, for: id)
    }
}
