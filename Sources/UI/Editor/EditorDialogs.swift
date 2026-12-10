import AppKit
import Core

/// Диалоги редактора: переход на строку, несохранённые правки.
@MainActor
enum EditorDialogs {
    /// Ответ на вопрос о несохранённых правках.
    enum UnsavedChoice {
        case save, discard, cancel
    }

    /// ⌘L: «строка[:колонка]». Неверный ввод — диалог закрывается без перехода.
    static func askGoToLine(current: String, in window: NSWindow, completion: @escaping (TextPosition) -> Void) {
        let alert = NSAlert()
        alert.messageText = "Go to Line:Column"
        alert.informativeText = "[Line] [:column]"
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Cancel")
        let field = NSTextField(string: current)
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
            alert.messageText = "Сохранить изменения в «\(fileNames[0])»?"
        } else {
            alert.messageText = "Сохранить изменения в \(fileNames.count) файлах?"
            alert.informativeText = fileNames.joined(separator: "\n")
        }
        alert.addButton(withTitle: "Сохранить")
        alert.addButton(withTitle: "Не сохранять")
        alert.addButton(withTitle: "Отмена")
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
    /// Закрыть вкладку; с правками — после вопроса «Сохранить?». Ошибка сохранения оставляет вкладку.
    @MainActor
    public func closeAsking(_ path: RepoPath, in window: NSWindow?) {
        guard let document = document(for: path) else { return }
        guard document.hasUnsavedChanges else {
            close(path)
            return
        }
        EditorDialogs.askAboutUnsaved(fileNames: [document.title], in: window) { choice in
            switch choice {
            case .save:
                Task { @MainActor in
                    if await self.save(path) { self.close(path) }
                }
            case .discard:
                self.close(path)
            case .cancel:
                break
            }
        }
    }

    /// Можно ли закрыть окно проекта: без правок — сразу; иначе вопрос «Сохранить все?».
    /// `completion(true)` — закрывать.
    @MainActor
    public func confirmClosingWindow(_ window: NSWindow?, completion: @escaping (Bool) -> Void) {
        let dirty = documents.filter(\.hasUnsavedChanges)
        guard !dirty.isEmpty else {
            completion(true)
            return
        }
        EditorDialogs.askAboutUnsaved(fileNames: dirty.map(\.path.rawValue), in: window) { choice in
            switch choice {
            case .save:
                Task { @MainActor in completion(await self.saveAll()) }
            case .discard:
                completion(true)
            case .cancel:
                completion(false)
            }
        }
    }
}
