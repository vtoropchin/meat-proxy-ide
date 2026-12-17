import AppKit
import Core

/// Диалоги редактора: переход на строку, несохранённые правки.
@MainActor
enum EditorDialogs {
    /// ⌘L: «строка[:колонка]». Неверный ввод — диалог закрывается без перехода.
    static func askGoToLine(current: String, in window: NSWindow, completion: @escaping (TextPosition) -> Void) {
        let alert = NSAlert()
        alert.messageText = String(localized: "Go to Line:Column", table: "UIWorkspace", comment: "Alert title")
        alert.informativeText = String(localized: "[Line] [:column]", table: "UIWorkspace", comment: "Alert text, input format")
        alert.addButton(withTitle: String(localized: "OK", table: "UIWorkspace", comment: "Button"))
        alert.addButton(withTitle: String(localized: "Cancel", table: "UIWorkspace", comment: "Button"))
        let field = NSTextField(string: current).disableFocusRing()
        field.frame = NSRect(x: 0, y: 0, width: 220, height: 24)
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        alert.beginSheetModal(for: window) { response in
            guard response == .alertFirstButtonReturn, let position = TextPosition.parse(field.stringValue) else { return }
            completion(position)
        }
    }

    /// Вопрос перед закрытием вкладки или окна с несохранёнными правками.
    static func askAboutUnsaved(fileNames: [String], in window: NSWindow?, completion: @escaping (UnsavedChoice) -> Void) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        if fileNames.count == 1 {
            alert.messageText = String(localized: "Save changes to “\(fileNames[0])”?", table: "UIWorkspace", comment: "Alert title; %@ is a file name")
        } else {
            alert.messageText = String(localized: "Save changes to \(fileNames.count) files?", table: "UIWorkspace", comment: "Alert title; number of files")
            alert.informativeText = fileNames.joined(separator: "\n")
        }
        alert.addButton(withTitle: String(localized: "Save", table: "UIWorkspace", comment: "Button"))
        alert.addButton(withTitle: String(localized: "Don’t Save", table: "UIWorkspace", comment: "Button"))
        alert.addButton(withTitle: String(localized: "Cancel", table: "UIWorkspace", comment: "Button"))
        let map: (NSApplication.ModalResponse) -> UnsavedChoice = { response in
            switch response {
            case .alertFirstButtonReturn: .save
            case .alertSecondButtonReturn: .discard
            default: .cancel
            }
        }
        if let window {
            alert.beginSheetModal(for: window) { completion(map($0)) }
        } else {
            completion(map(alert.runModal()))
        }
    }
}

extension EditorSession {
    /// Закрыть вкладку; с правками — после вопроса «Сохранить?». Решение по ответу — в Core.
    @MainActor
    public func closeAsking(_ path: RepoPath, in window: NSWindow?) {
        guard let document = document(for: path) else { return }
        guard document.hasUnsavedChanges else {
            close(path)
            return
        }
        EditorDialogs.askAboutUnsaved(fileNames: [document.title], in: window) { choice in
            Task { @MainActor in await self.close(path, resolving: choice) }
        }
    }

    /// Можно ли закрыть окно проекта: без правок — сразу; иначе вопрос «Сохранить все?».
    /// `completion(true)` — закрывать.
    @MainActor
    public func confirmClosingWindow(_ window: NSWindow?, completion: @escaping (Bool) -> Void) {
        let dirty = unsavedDocuments
        guard !dirty.isEmpty else {
            completion(true)
            return
        }
        EditorDialogs.askAboutUnsaved(fileNames: dirty.map(\.path.rawValue), in: window) { choice in
            Task { @MainActor in completion(await self.resolveUnsavedForClosing(choice)) }
        }
    }
}
