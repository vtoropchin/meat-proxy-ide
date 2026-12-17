import AppKit
import Core

/// Диалоги файловых операций дерева проекта — листы окна проекта. Только показ: что спросить
/// и подходит ли ответ, решает `Core.ProjectFileOperations`.
@MainActor
final class FileOperationDialogs: FileOperationPrompting {
    private let window: @MainActor () -> NSWindow?

    init(window: @escaping @MainActor () -> NSWindow?) {
        self.window = window
    }

    func askName(_ prompt: NamePrompt) async -> String? {
        let field = Self.field(prompt.initial)
        let alert = Self.alert(prompt.title, error: prompt.error)
        alert.accessoryView = field
        guard await run(alert, focus: field, selecting: Self.stemLength(prompt.initial)) else { return nil }
        return field.stringValue
    }

    func askDirectory(_ prompt: DirectoryPrompt) async -> String? {
        let field = Self.field(prompt.initial)
        field.placeholderString = String(localized: "Path from the project root (empty — the root)", table: "UIWorkspace", comment: "Field placeholder")
        let alert = Self.alert(prompt.title, error: prompt.error)
        alert.accessoryView = field
        guard await run(alert, focus: field) else { return nil }
        return field.stringValue
    }

    func askCopy(_ prompt: CopyPrompt) async -> CopyRequest? {
        let name = Self.field(prompt.name)
        let directory = Self.field(prompt.directory)
        directory.placeholderString = String(localized: "Project root", table: "UIWorkspace", comment: "Field placeholder")
        let form = NSView(frame: NSRect(x: 0, y: 0, width: 320, height: 100))
        let labels = [(String(localized: "New name:", table: "UIWorkspace", comment: "Copy dialog label"), 80.0), (String(localized: "To directory:", table: "UIWorkspace", comment: "Copy dialog label"), 28.0)]
        for (text, y) in labels {
            let label = NSTextField(labelWithString: text)
            label.frame = NSRect(x: 0, y: y, width: 320, height: 18)
            form.addSubview(label)
        }
        name.frame.origin.y = 54
        directory.frame.origin.y = 2
        form.addSubview(name)
        form.addSubview(directory)
        name.nextKeyView = directory
        directory.nextKeyView = name
        let alert = Self.alert(prompt.title, error: prompt.error)
        alert.accessoryView = form
        guard await run(alert, focus: name, selecting: Self.stemLength(prompt.name)) else { return nil }
        return CopyRequest(name: name.stringValue, directory: directory.stringValue)
    }

    func confirmDelete(_ prompt: DeletePrompt) async -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = prompt.title
        alert.informativeText = prompt.details
        alert.addButton(withTitle: String(localized: "Delete", table: "UIWorkspace", comment: "Button"))
        alert.addButton(withTitle: String(localized: "Cancel", table: "UIWorkspace", comment: "Button"))
        return await present(alert) == .alertFirstButtonReturn
    }

    func showError(_ message: String) async {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = String(localized: "File operation failed", table: "UIWorkspace", comment: "Alert title")
        alert.informativeText = message
        _ = await present(alert)
    }

    // MARK: - Внутреннее

    private static func field(_ text: String) -> NSTextField {
        let field = NSTextField(string: text).disableFocusRing()
        field.frame = NSRect(x: 0, y: 0, width: 320, height: 24)
        field.lineBreakMode = .byTruncatingHead
        field.cell?.usesSingleLineMode = true
        field.cell?.isScrollable = true
        return field
    }

    private static func alert(_ title: String, error: String?) -> NSAlert {
        let alert = NSAlert()
        alert.messageText = title
        if let error { alert.informativeText = error }
        alert.addButton(withTitle: String(localized: "OK", table: "UIWorkspace", comment: "Button"))
        alert.addButton(withTitle: String(localized: "Cancel", table: "UIWorkspace", comment: "Button"))
        return alert
    }

    /// Длина имени без расширения (UTF-16): её выделяет поле имени.
    static func stemLength(_ name: String) -> Int {
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return name.utf16.count }
        return name[..<dot].utf16.count
    }

    private func run(_ alert: NSAlert, focus field: NSTextField, selecting length: Int? = nil) async -> Bool {
        alert.layout()
        alert.window.initialFirstResponder = field
        if let length {
            // Поле получает редактор, когда лист уже показан.
            Task { @MainActor [weak field] in
                field?.currentEditor()?.selectedRange = NSRange(location: 0, length: length)
            }
        }
        return await present(alert) == .alertFirstButtonReturn
    }

    private func present(_ alert: NSAlert) async -> NSApplication.ModalResponse {
        guard let window = window() else { return .cancel }
        return await withCheckedContinuation { continuation in
            alert.beginSheetModal(for: window) { continuation.resume(returning: $0) }
        }
    }
}
