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
