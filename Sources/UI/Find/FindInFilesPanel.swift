import AppKit
import Core
import SwiftUI

extension PanelDescriptor {
    /// Панель Find in Files (снизу): заменяет заглушку `.find`. `makeSearcher` — поиск по
    /// файлам проекта окна (ripgrep или git grep; собирает Main).
    public static func findPanel(
        makeSearcher: @escaping @MainActor (ProjectContext) -> any TextSearching
    ) -> PanelDescriptor {
        PanelDescriptor(id: .find, title: String(localized: "Find", table: "UIWorkspace", comment: "Tool window title"), zone: .bottom, order: 300, symbol: "magnifyingglass") { context in
            FindInFilesView(model: FindInFilesModel(searcher: makeSearcher(context)), open: { path, position in
                Task { await context.editor.open(path, at: position) }
            })
        }
    }
}

extension Command {
    /// ⌘⇧F: показать панель Find и поставить фокус в поле запроса (с выделенным текстом,
    /// чтобы новый ввод заменил прежний запрос). Заменяет стандартную команду по тому же ID.
    public static var findInFilesCommand: Command {
        .projectWindow(
            .findInFiles, String(localized: "Find in Files…", table: "UIWorkspace", comment: "Menu command"), MenuPlacement(.edit, group: 2, order: 100),
            isEnabled: { $0.context.layout.zone(of: .find) != nil },
            perform: { window in
                window.showPanel(.find)
                FindQueryField.focus(in: window.window)
            })
    }
}

/// Панель поиска: строка запроса с параметрами, состояние и результаты по файлам.
struct FindInFilesView: View {
    @State var model: FindInFilesModel
    let open: @MainActor (RepoPath, TextPosition) -> Void
    @State private var selection: FindResultRow.ID?
    @State private var maskText = ""

    /// Задержка поиска при вводе: не запускать git на каждую букву.
    static let typingDelay: Duration = .milliseconds(300)

    var body: some View {
        VStack(spacing: 0) {
            queryBar
            Divider().overlay(Color.theme(.separator))
            results
        }
        .background(Color.theme(.panelBackground))
        .task(id: model.query) {
            try? await Task.sleep(for: Self.typingDelay)
            guard !Task.isCancelled else { return }
            model.searchIfChanged()
        }
    }

    // MARK: - Строка запроса

    private var queryBar: some View {
        HStack(spacing: 6) {
            FindQueryField(text: $model.query.pattern, onSubmit: { model.search() })
                .frame(minWidth: 160, maxWidth: .infinity)
            toggle("Aa", help: String(localized: "Match Case", table: "UIWorkspace", comment: "Search option tooltip"), isOn: $model.query.isCaseSensitive)
            toggle("W", help: String(localized: "Words", table: "UIWorkspace", comment: "Search option tooltip"), isOn: $model.query.isWholeWord)
            toggle(".*", help: String(localized: "Regex", table: "UIWorkspace", comment: "Search option tooltip"), isOn: $model.query.isRegex)
            Text("File mask:", tableName: "UIWorkspace").font(.system(size: 11)).foregroundStyle(Color.theme(.textSecondary))
            TextField("*.swift, !*Tests*", text: $maskText)
                .textFieldStyle(.roundedBorder)
                .noFocusRing()
                .controlSize(.small)
                .font(.system(size: 11))
                .frame(width: 150)
                .onChange(of: maskText) { _, text in model.query.fileMask = FileMask(text) }
            status.frame(minWidth: 150, alignment: .trailing)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
    }

    private func toggle(_ title: String, help: String, isOn: Binding<Bool>) -> some View {
        Toggle(title, isOn: isOn)
            .toggleStyle(.button)
            .controlSize(.small)
            .font(.system(size: 11, weight: .semibold, design: .monospaced))
            .help(help)
            .accessibilityLabel(help)
    }

    @ViewBuilder private var status: some View {
        HStack(spacing: 6) {
            if model.isSearching {
                ProgressView().controlSize(.small)
                Button(String(localized: "Stop", table: "UIWorkspace", comment: "Stops a running search")) { model.cancel() }.controlSize(.small).buttonStyle(.link)
            }
            Text(FindStatusText.make(model))
                .font(.system(size: 11))
                .foregroundStyle(Color.theme(model.state.isFailure ? .statusError : .textSecondary))
                .lineLimit(1)
                .truncationMode(.tail)
        }
    }

    // MARK: - Результаты

    private var results: some View {
        let rows = FindResultRow.rows(model.files)
        return List(rows, selection: $selection) { row in
            Group {
                switch row.kind {
                case .file(let path, let count):
                    FindFileRow(path: path, count: count)
                case .match(let match):
                    FindMatchRow(match: match)
                }
            }
            .hoverListRow(isSelected: selection == row.id)
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .environment(\.defaultMinListRowHeight, 18)
        .contextMenu(forSelectionType: FindResultRow.ID.self) { _ in } primaryAction: { ids in
            guard let id = ids.first, let target = FindResultRow.target(id, in: model.files) else { return }
            open(target.path, target.position)
        }
        .onChange(of: model.resultQuery) { selection = nil }
        .overlay {
            if rows.isEmpty, model.resultQuery != nil, !model.isSearching, !model.state.isFailure {
                Text("Nothing found", tableName: "UIWorkspace").font(.system(size: 12)).foregroundStyle(Color.theme(.textDisabled))
            }
        }
    }
}

/// Строка состояния поиска.
enum FindStatusText {
    @MainActor static func make(_ model: FindInFilesModel) -> String {
        if case .failed(let message) = model.state { return message }
        guard model.resultQuery != nil else { return "" }
        let matches = model.matchCount == 1 ? String(localized: "1 match", table: "UIWorkspace", comment: "Find status, exactly one match") : String(localized: "\(model.matchCount) matches", table: "UIWorkspace", comment: "Find status, number of matches")
        let files = model.files.count == 1 ? String(localized: "1 file", table: "UIWorkspace", comment: "Find status, after “N matches in”, exactly one file") : String(localized: "\(model.files.count) files", table: "UIWorkspace", comment: "Find status, after “N matches in”")
        let suffix = model.isTruncated
            ? " " + String(localized: "(first \(model.matchCount) shown)", table: "UIWorkspace", comment: "Find status suffix for truncated results") : model.state == .stopped ? " " + String(localized: "(stopped)", table: "UIWorkspace", comment: "Find status suffix for a stopped search") : ""
        return model.matchCount == 0 && model.isSearching ? String(localized: "Searching…", table: "UIWorkspace", comment: "Search in progress") : String(localized: "\(matches) in \(files)\(suffix)", table: "UIWorkspace", comment: "Find status: matches, files, optional suffix")
    }
}

extension FindInFilesModel.State {
    var isFailure: Bool {
        if case .failed = self { return true }
        return false
    }
}

/// Строка списка результатов: заголовок файла или совпадение.
struct FindResultRow: Identifiable {
    enum ID: Hashable {
        case file(RepoPath)
        case match(RepoPath, index: Int)
    }

    enum Kind {
        case file(RepoPath, count: Int)
        case match(TextSearchMatch)
    }

    let id: ID
    let kind: Kind

    static func rows(_ files: [FileSearchMatches]) -> [FindResultRow] {
        var rows: [FindResultRow] = []
        rows.reserveCapacity(files.reduce(files.count) { $0 + $1.matches.count })
        for file in files {
            rows.append(FindResultRow(id: .file(file.path), kind: .file(file.path, count: file.matches.count)))
            for (index, match) in file.matches.enumerated() {
                rows.append(FindResultRow(id: .match(file.path, index: index), kind: .match(match)))
            }
        }
        return rows
    }

    /// Куда перейти по строке: совпадение — на его позицию, файл — на первое совпадение.
    static func target(_ id: ID, in files: [FileSearchMatches]) -> (path: RepoPath, position: TextPosition)? {
        switch id {
        case .file(let path):
            guard let first = files.first(where: { $0.path == path })?.matches.first else { return nil }
            return (path, first.position)
        case .match(let path, let index):
            guard let file = files.first(where: { $0.path == path }), file.matches.indices.contains(index)
            else { return nil }
            return (path, file.matches[index].position)
        }
    }
}

private struct FindFileRow: View {
    let path: RepoPath
    let count: Int

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "doc.text").font(.system(size: 11)).foregroundStyle(Color.theme(.textSecondary))
            Text(path.fileName).font(.system(size: 12, weight: .semibold)).foregroundStyle(Color.theme(.textPrimary))
            Text(directory).font(.system(size: 11)).foregroundStyle(Color.theme(.textSecondary)).lineLimit(1)
                .truncationMode(.head)
            Spacer(minLength: 4)
            Text("\(count)").font(.system(size: 11)).foregroundStyle(Color.theme(.textSecondary))
        }
    }

    private var directory: String {
        let raw = path.rawValue
        guard let slash = raw.lastIndex(of: "/") else { return "" }
        return String(raw[..<slash])
    }
}

private struct FindMatchRow: View {
    let match: TextSearchMatch

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("\(match.line)")
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(Color.theme(.editorLineNumber))
                .frame(minWidth: 36, alignment: .trailing)
            Text(FindPreview.attributed(match))
                .font(.system(size: 12, design: .monospaced))
                .lineLimit(1)
        }
        .padding(.leading, 12)
    }
}

/// Превью строки с подсветкой совпадений.
enum FindPreview {
    static func attributed(_ match: TextSearchMatch) -> AttributedString {
        var text = AttributedString(match.preview)
        text.foregroundColor = Color.theme(.textPrimary)
        let utf16 = match.preview.utf16
        for range in match.previewRanges {
            guard range.upperBound <= utf16.count,
                  let lower = String.Index(utf16.index(utf16.startIndex, offsetBy: range.lowerBound), within: match.preview),
                  let upper = String.Index(utf16.index(utf16.startIndex, offsetBy: range.upperBound), within: match.preview),
                  let attributed = Range(lower..<upper, in: text)
            else { continue }
            text[attributed].backgroundColor = Color.theme(.editorSelection)
            text[attributed].font = .system(size: 12, weight: .bold, design: .monospaced)
        }
        return text
    }
}

/// Поле запроса: `NSSearchField`, чтобы ⌘⇧F мог поставить в него фокус из меню.
struct FindQueryField: NSViewRepresentable {
    static let identifier = NSUserInterfaceItemIdentifier("findInFiles.query")

    @Binding var text: String
    let onSubmit: () -> Void

    func makeNSView(context: Context) -> NSSearchField {
        let field = NSSearchField().disableFocusRing()
        field.identifier = Self.identifier
        field.placeholderString = String(localized: "Text to find", table: "UIWorkspace", comment: "Search field placeholder")
        field.controlSize = .small
        field.font = .systemFont(ofSize: 12)
        field.sendsSearchStringImmediately = true
        field.sendsWholeSearchString = false
        field.delegate = context.coordinator
        field.target = context.coordinator
        field.action = #selector(Coordinator.submit(_:))
        field.stringValue = text
        return field
    }

    func updateNSView(_ field: NSSearchField, context: Context) {
        context.coordinator.parent = self
        if field.stringValue != text { field.stringValue = text }
    }

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    @MainActor
    final class Coordinator: NSObject, NSSearchFieldDelegate {
        var parent: FindQueryField

        init(parent: FindQueryField) {
            self.parent = parent
        }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSSearchField else { return }
            parent.text = field.stringValue
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            guard selector == #selector(NSResponder.insertNewline(_:)) else { return false }
            parent.text = control.stringValue
            parent.onSubmit()
            return true
        }

        @objc func submit(_ sender: NSSearchField) {
            parent.text = sender.stringValue
        }
    }

    /// Фокус в поле запроса окна с выделением текста. Панель создаётся при первом показе:
    /// поле может появиться в иерархии на следующем проходе цикла.
    @MainActor static func focus(in window: NSWindow?, attempts: Int = 20) {
        guard let window else { return }
        if let field = window.contentView.flatMap({ find(in: $0) }) {
            window.makeFirstResponder(field)
            field.currentEditor()?.selectAll(nil)
        } else if attempts > 0 {
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(25)) {
                focus(in: window, attempts: attempts - 1)
            }
        }
    }

    @MainActor static func find(in view: NSView) -> NSSearchField? {
        if let field = view as? NSSearchField, field.identifier == identifier { return field }
        for subview in view.subviews {
            if let field = find(in: subview) { return field }
        }
        return nil
    }
}
