import AppKit
import Core

// Файловые операции дерева проекта (⌘C/⌘X/⌘V, F5, F6, ⇧F6, ⌫). Команды идут по цепочке
// ответчиков и доступны, только пока фокус в дереве: в редакторе и полях ввода ⌘C/⌘X/⌘V
// остаются текстовыми. Правила и сценарии — `Core.ProjectFileOperations`; здесь — выделение,
// буфер обмена и обновление дерева.

/// Действия дерева, у которых нет стандартного селектора AppKit.
@MainActor
@objc protocol ProjectTreeFileActions {
    /// F5: копия с выбором имени и каталога.
    @objc func copyTreeItems(_ sender: Any?)
    /// F6: переместить в другой каталог.
    @objc func moveTreeItems(_ sender: Any?)
    /// ⇧F6: переименовать.
    @objc func renameTreeItem(_ sender: Any?)
    /// ⌫: в корзину после подтверждения.
    @objc func deleteTreeItems(_ sender: Any?)
}

extension CommandID {
    static let projectTreeCopyTo: CommandID = "projectTreeCopyTo"
    static let projectTreeMove: CommandID = "projectTreeMove"
    static let projectTreeRename: CommandID = "projectTreeRename"
    static let projectTreeDelete: CommandID = "projectTreeDelete"
}

extension Command {
    /// Refactor ▸ Copy… / Move… / Rename… и Edit ▸ Delete — слот «Дерево проекта» `AppCommands`.
    ///
    /// У Delete нет сочетания в меню: пункт меню с ⌫ перехватывает клавишу и тогда, когда он
    /// недоступен, — Backspace перестал бы доходить до редактора и терминала. ⌫ и ⌦ обрабатывает
    /// само дерево (`ProjectOutlineView.keyDown`).
    public static var projectTreeFileCommands: [Command] {
        let refactor = MenuID("Refactor")
        func command(
            _ id: CommandID, _ title: String, _ menu: MenuPlacement, _ shortcut: Shortcut?, _ action: Selector
        ) -> Command {
            Command(
                spec: CommandSpec(id: id, title: title, menu: menu, defaultShortcut: shortcut),
                action: .responder(action))
        }
        return [
            command(
                .projectTreeCopyTo, String(localized: "Copy…", table: "UIWorkspace", comment: "Menu item: copy a file to another path"), MenuPlacement(refactor, group: 0, order: 100), .stroke(.function(5), []),
                #selector(ProjectTreeFileActions.copyTreeItems(_:))),
            command(
                .projectTreeMove, String(localized: "Move…", table: "UIWorkspace", comment: "Menu item"), MenuPlacement(refactor, group: 0, order: 200), .stroke(.function(6), []),
                #selector(ProjectTreeFileActions.moveTreeItems(_:))),
            command(
                .projectTreeRename, String(localized: "Rename…", table: "UIWorkspace", comment: "Menu item"), MenuPlacement(refactor, group: 0, order: 300),
                .stroke(.function(6), [.shift]), #selector(ProjectTreeFileActions.renameTreeItem(_:))),
            command(
                .projectTreeDelete, String(localized: "Delete", table: "UIWorkspace", comment: "Menu item"), MenuPlacement(.edit, group: 1, order: 500), nil,
                #selector(ProjectTreeFileActions.deleteTreeItems(_:))),
        ]
    }
}

extension NSPasteboard.PasteboardType {
    /// Признак «вырезано» рядом с file URL: вставка в дерево переместит файлы.
    static let projectTreeCut = NSPasteboard.PasteboardType("io.github.meatproxyide.project-tree-cut")
}

extension ProjectTreeView: ProjectTreeFileActions {
    // MARK: Что выбрано

    /// Выбранные пути без корня проекта: то, что можно вырезать, переместить, удалить.
    private var mutablePaths: [RepoPath] {
        let nodes = actionNodes
        return nodes.contains(where: \.isRoot) ? [] : nodes.map(\.path)
    }

    private var pasteDirectory: RepoPath {
        guard let node = actionNodes.first else { return RepoPath("") }
        return node.isDirectory ? node.path : FileOperationRules.parent(of: node.path)
    }

    private var pasteboardFiles: [String] {
        let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [NSURL]
        return (urls ?? []).compactMap { $0.filePathURL?.path }
    }

    // MARK: Действия

    @objc(copy:) func copyFiles(_ sender: Any?) {
        writeToPasteboard(actionNodes.map { tree.absolutePath(of: $0) }, cut: false)
    }

    @objc(cut:) func cutFiles(_ sender: Any?) {
        writeToPasteboard(mutablePaths.map(absolutePath), cut: true)
    }

    @objc(paste:) func pasteFiles(_ sender: Any?) {
        let sources = pasteboardFiles
        guard !sources.isEmpty else { return }
        let cut = pasteboard.types?.contains(.projectTreeCut) == true
        let changeCount = pasteboard.changeCount
        let directory = pasteDirectory
        let moved = cut ? sources.compactMap { context.root.relativePath(ofFile: $0) } : []
        run(touching: moved) { operations in
            let results = await operations.paste(sources, cut: cut, into: directory)
            // После перемещения прежние URL мертвы: в буфере — новые, уже без признака cut.
            if cut, !results.isEmpty, self.pasteboard.changeCount == changeCount {
                self.writeToPasteboard(results.map(self.absolutePath), cut: false)
            }
            return results
        }
    }

    @objc func copyTreeItems(_ sender: Any?) {
        let paths = mutablePaths
        run { await $0.copy(paths) }
    }

    @objc func moveTreeItems(_ sender: Any?) {
        let paths = mutablePaths
        run(touching: paths) { await $0.move(paths) }
    }

    @objc func renameTreeItem(_ sender: Any?) {
        let paths = mutablePaths
        guard paths.count == 1 else { return }
        run(touching: paths) { await $0.rename(paths[0]) }
    }

    @objc func deleteTreeItems(_ sender: Any?) {
        let paths = mutablePaths
        guard !paths.isEmpty else { return }
        run(touching: paths) { operations in
            await operations.delete(paths)
            return []
        }
    }

    // MARK: Доступность

    /// `nil` — пункт не про файловые операции.
    func isFileActionEnabled(_ menuItem: NSMenuItem) -> Bool? {
        let available: Bool
        switch menuItem.action {
        case #selector(copyFiles(_:)): available = !actionNodes.isEmpty
        case #selector(cutFiles(_:)), #selector(copyTreeItems(_:)), #selector(moveTreeItems(_:)),
            #selector(deleteTreeItems(_:)):
            available = !mutablePaths.isEmpty
        case #selector(renameTreeItem(_:)): available = mutablePaths.count == 1
        case #selector(pasteFiles(_:)): available = !pasteboardFiles.isEmpty
        default: return nil
        }
        // Пункт главного меню ищет цель и в цепочке главного окна, когда ключевое — лист или
        // попап: команда действует, только пока фокус в дереве. Контекстное меню — всегда дерево.
        let isContextMenu = menuItem.menu != nil && menuItem.menu === outlineView.menu
        guard isContextMenu || isTreeFocused else { return false }
        return available && context.fileOperating != nil
    }

    private var isTreeFocused: Bool {
        guard let window, window.firstResponder === outlineView, window.attachedSheet == nil else { return false }
        return NSApp.keyWindow == nil || NSApp.keyWindow === window
    }

    // MARK: Контекстное меню

    func addFileOperationItems(to menu: NSMenu, hasSelection: Bool) {
        guard context.fileOperating != nil else { return }
        func add(_ title: String, _ action: Selector, key: String = "", modifiers: NSEvent.ModifierFlags = []) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.keyEquivalentModifierMask = modifiers
            item.target = self
            menu.addItem(item)
        }
        func function(_ number: Int) -> String {
            UnicodeScalar(NSF1FunctionKey + number - 1).map { String(Character($0)) } ?? ""
        }
        if hasSelection {
            add(String(localized: "Cut", table: "UIWorkspace", comment: "Menu item"), #selector(cutFiles(_:)), key: "x", modifiers: .command)
            add(String(localized: "Copy", table: "UIWorkspace", comment: "Menu item"), #selector(copyFiles(_:)), key: "c", modifiers: .command)
        }
        add(String(localized: "Paste", table: "UIWorkspace", comment: "Menu item"), #selector(pasteFiles(_:)), key: "v", modifiers: .command)
        if hasSelection {
            menu.addItem(.separator())
            add(String(localized: "Copy…", table: "UIWorkspace", comment: "Menu item: copy a file to another path"), #selector(copyTreeItems(_:)), key: function(5))
            add(String(localized: "Move…", table: "UIWorkspace", comment: "Menu item"), #selector(moveTreeItems(_:)), key: function(6))
            add(String(localized: "Rename…", table: "UIWorkspace", comment: "Menu item"), #selector(renameTreeItem(_:)), key: function(6), modifiers: .shift)
            add(String(localized: "Delete", table: "UIWorkspace", comment: "Menu item"), #selector(deleteTreeItems(_:)))
        }
        menu.addItem(.separator())
    }

    // MARK: Внутреннее

    private func absolutePath(_ path: RepoPath) -> String {
        let root = tree.root.path
        return root.hasSuffix("/") ? root + path.rawValue : root + "/" + path.rawValue
    }

    private func writeToPasteboard(_ paths: [String], cut: Bool) {
        guard !paths.isEmpty else { return }
        pasteboard.clearContents()
        pasteboard.writeObjects(paths.map { URL(fileURLWithPath: $0) as NSURL })
        if cut {
            pasteboard.addTypes([.projectTreeCut], owner: nil)
            pasteboard.setData(Data(), forType: .projectTreeCut)
        }
    }

    /// Выполнить операцию и показать её итог в дереве, не дожидаясь событий файловой системы:
    /// перечитать затронутые каталоги (`touching` — прежние пути) и выбрать первый результат.
    private func run(
        touching paths: [RepoPath] = [], _ body: @escaping @MainActor (ProjectFileOperations) async -> [RepoPath]
    ) {
        guard let operations = fileOperations, !operations.isRunning else { return }
        fileTask = Task { [weak self] in
            let results = await body(operations)
            guard let self else { return }
            let changed = Set(paths + results)
            if !changed.isEmpty { reload(await tree.apply(WorkspaceChange(paths: changed))) }
            if let first = results.first { await reveal(first) }
        }
    }
}
