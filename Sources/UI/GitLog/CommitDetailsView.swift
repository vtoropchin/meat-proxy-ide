import Core
import SwiftUI

/// Детали выбранного коммита: сообщение, автор, хэши, файлы. Выбор файла (щелчок, стрелки)
/// открывает его дифф в центральной области; двойной щелчок и Enter — тоже (уже показанный
/// дифф только выбирается, закрытая вкладка открывается снова). Щелчок по уже выбранной строке
/// выбор не меняет: закрытую вкладку того же файла открывают двойной щелчок или Enter.
/// Фокус списку по щелчку отдаёт `FileListFocusRecognizer` (подключает панель).
/// Файлы показаны деревом каталогов или плоским списком (`GitLogModel.fileListMode`, кнопка над
/// списком); сам список — `CommitFilesList`, общий с окном Push; в обоих режимах это один `List`
/// из строк `GitLogModel.files`. Каталог
/// сворачивают шеврон, ←/→, Enter и двойной щелчок; дифф он не открывает. ←/→ переводят выделение
/// на родителя и первого ребёнка (`TreeArrowNavigation`).
struct CommitDetailsView: View {
    let model: GitLogModel
    let onOpenFile: (RepoPath) -> Void

    var body: some View {
        Group {
            if let details = model.details {
                if model.hasMultipleSelection { multiContent(details) } else { content(details) }
            } else {
                Text("Select a commit", tableName: "UIGit", comment: "Empty state of commit details")
                    .font(.system(size: 12))
                    .foregroundStyle(Color.theme(.textDisabled))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Color.theme(.panelBackground))
    }

    /// Несколько коммитов: сводка и объединённый список их файлов.
    private func multiContent(_ details: CommitDetails) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    Text("\(model.selectedIDs.count) commits selected", tableName: "UIGit", comment: "Commit details when several commits are selected; argument is the count")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color.theme(.textPrimary))
                    ForEach(model.selectedCommits) { commit in
                        HStack(spacing: 6) {
                            Text(commit.id.short())
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(Color.theme(.textSecondary))
                            Text(commit.summaryLine)
                                .font(.system(size: 12))
                                .foregroundStyle(Color.theme(.textPrimary))
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8)
            }
            .frame(maxHeight: 160)
            Divider().overlay(Color.theme(.separator))
            files(details)
        }
    }

    private func content(_ details: CommitDetails) -> some View {
        let commit = details.commit
        return VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    Text(commit.subject)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color.theme(.textPrimary))
                    if !commit.body.isEmpty {
                        Text(commit.body)
                            .font(.system(size: 12))
                            .foregroundStyle(Color.theme(.textPrimary))
                    }
                    Text("\(commit.author.name) <\(commit.author.email)>")
                        .font(.system(size: 11))
                        .foregroundStyle(Color.theme(.textSecondary))
                    Text(LogFormatting.fullDate(commit.author.timestamp))
                        .font(.system(size: 11))
                        .foregroundStyle(Color.theme(.textSecondary))
                    Text(commit.id.hex)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(Color.theme(.textSecondary))
                    if !commit.parents.isEmpty {
                        Text(String(localized: "Parents: \(commit.parents.map { $0.short() }.joined(separator: ", "))", table: "UIGit", comment: "Commit details; argument is a list of short hashes"))
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(Color.theme(.textSecondary))
                    }
                }
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8)
            }
            .frame(maxHeight: 160)
            Divider().overlay(Color.theme(.separator))
            files(details)
        }
    }

    @ViewBuilder
    private func files(_ details: CommitDetails) -> some View {
        if let error = details.filesError {
            message(error.message.isEmpty ? String(localized: "Cannot load files", table: "UIGit", comment: "Commit details error") : error.message)
        } else if let files = details.files {
            if files.isEmpty {
                message(String(localized: "No changed files", table: "UIGit", comment: "Commit details empty state"))
            } else {
                CommitFilesList(state: model.files, onOpenFile: onOpenFile)
            }
        } else {
            message(String(localized: "Loading…", table: "UIGit", comment: "Commit details loading"))
        }
    }

    /// Направление ←/→ для `TreeArrowNavigation`; см. `CommitFilesList.treeArrow`.
    static func treeArrow(_ key: SwiftUI.KeyEquivalent, modifiers: EventModifiers) -> TreeArrowDirection? {
        CommitFilesList.treeArrow(key, modifiers: modifiers)
    }

    private func message(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 12))
            .foregroundStyle(Color.theme(.textDisabled))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Флажки строк списка: что войдёт в коммит (панель коммита).
struct FileListInclusion {
    var state: @MainActor (CommitFileRow.ID) -> SelectionState
    var toggle: @MainActor (Set<CommitFileRow.ID>) -> Void
}

/// Пункт контекстного меню списка файлов.
struct FileListMenuItem {
    var title: String
    var isEnabled = true
    var action: @MainActor () -> Void
}

/// Список файлов набора изменений: переключатель дерево / список и сам список. Общий для панели
/// коммита, деталей коммита в Git log, окна Push и панели Pull Requests; состояние —
/// `CommitFileListState`. Двойной щелчок и Enter по файлу вызывают `onOpenFile`, выбор строки — тоже,
/// если `opensOnSelection` (списки главного окна: preview-вкладка); группу и каталог сворачивают
/// шеврон, ←/→, Enter и двойной щелчок. С `inclusion` у строк есть флажки (пробел переключает
/// выделенные), и выделять можно несколько строк.
struct CommitFilesList: View {
    let state: CommitFileListState
    var opensOnSelection = true
    /// `false` — переключатель режима владелец ставит сам (`CommitFilesModeBar`).
    var showsModeBar = true
    var inclusion: FileListInclusion?
    var menu: @MainActor (Set<CommitFileRow.ID>) -> [FileListMenuItem] = { _ in [] }
    let onOpenFile: (RepoPath) -> Void

    var body: some View {
        VStack(spacing: 0) {
            if showsModeBar { CommitFilesModeBar(mode: state.mode) }
            ScrollViewReader { scroll in
                list(scroll: scroll)
                    // Файл выделен переходом F7 / ⇧F7: строка видна.
                    .onChange(of: state.selectedFile) { _, path in
                        if let path { scroll.scrollTo(CommitFileRow.ID.file(path)) }
                    }
            }
        }
    }

    @ViewBuilder
    private func list(scroll: ScrollViewProxy) -> some View {
        let isTree = state.mode.mode == .tree
        if inclusion != nil {
            configured(
                List(state.rows, selection: Binding(get: { state.selectedRows }, set: { open(state.selectRows($0)) })) {
                    listRow($0, isTree: isTree)
                }, scroll: scroll)
        } else {
            configured(
                List(state.rows, selection: Binding(get: { state.selectedRow }, set: { open(state.selectRow($0)) })) {
                    listRow($0, isTree: isTree)
                }, scroll: scroll)
        }
    }

    /// Файл, выбранный в списке; `nil` — выбрана не строка файла.
    private func open(_ selected: RepoPath?) {
        if let selected, opensOnSelection { onOpenFile(selected) }
    }

    private func configured(_ list: some View, scroll: ScrollViewProxy) -> some View {
        list
            .contextMenu(forSelectionType: CommitFileRow.ID.self) { rows in
                let items = menu(rows)
                ForEach(items.indices, id: \.self) { index in
                    Button(items[index].title, action: items[index].action).disabled(!items[index].isEnabled)
                }
            } primaryAction: { rows in
                // Двойной щелчок и Enter: одна строка.
                guard rows.count == 1, let row = rows.first else { return }
                if case .file(let path) = row { onOpenFile(path) } else { state.toggle(row) }
            }
            .onKeyPress(keys: [.leftArrow, .rightArrow]) { press in
                guard let direction = Self.treeArrow(press.key, modifiers: press.modifiers),
                      let outcome = state.handleTreeArrow(direction)
                else { return .ignored }
                if case .select(let row) = outcome {
                    open(state.selectRow(row))
                    scroll.scrollTo(row)
                }
                return .handled
            }
            .onKeyPress(.space) {
                guard let inclusion, !state.selectedRows.isEmpty else { return .ignored }
                inclusion.toggle(state.selectedRows)
                return .handled
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
    }

    private func listRow(_ row: CommitFileRow, isTree: Bool) -> some View {
        rowView(row, isTree: isTree)
            .hoverListRow(isSelected: state.selectedRows.contains(row.id))
            .tag(row.id)
    }

    @ViewBuilder
    private func rowView(_ row: CommitFileRow, isTree: Bool) -> some View {
        let indent = DirectoryRow.indent(depth: row.depth)
        switch row.kind {
        case .file(let file):
            HStack(spacing: 4) {
                checkbox(row)
                FileRow(file: file, group: row.group, showsDirectory: !isTree)
            }
            .padding(.leading, isTree || row.group != nil ? indent + DirectoryRow.chevronWidth : 0)
        case .directory(let path, let title, let isExpanded):
            DirectoryRow(title: title, tooltip: path, isExpanded: isExpanded, checkbox: checkbox(row)) {
                state.toggle(row.id)
            }
            .padding(.leading, indent)
        case .group(let group, let fileCount, let isExpanded):
            DirectoryRow(
                title: group.title, detail: Self.count(fileCount), tooltip: group.title, isGroup: true,
                isExpanded: isExpanded, checkbox: checkbox(row)
            ) {
                state.toggle(row.id)
            }
        }
    }

    private func checkbox(_ row: CommitFileRow) -> InclusionCheckbox? {
        inclusion.map { inclusion in
            InclusionCheckbox(
                state: inclusion.state(row.id), isEnabled: row.group?.isSelectable != false,
                currentState: { inclusion.state(row.id) }, toggle: { inclusion.toggle([row.id]) })
        }
    }

    private static func count(_ files: Int) -> String {
        files == 1 ? String(localized: "1 file", table: "UIGit", comment: "Number of files, exactly one") : String(localized: "\(files) files", table: "UIGit", comment: "Number of files")
    }

    /// Направление ←/→ для `TreeArrowNavigation`; `nil` — нажатие не для дерева. Стрелки macOS
    /// приходят с флагами `numericPad` и `function`: модификаторами считаются только ⌥⇧⌘⌃.
    static func treeArrow(_ key: SwiftUI.KeyEquivalent, modifiers: EventModifiers) -> TreeArrowDirection? {
        guard modifiers.isDisjoint(with: [.option, .shift, .command, .control]) else { return nil }
        switch key {
        case .leftArrow: return .left
        case .rightArrow: return .right
        default: return nil
        }
    }
}

/// Флажок строки с третьим состоянием «часть файлов или строк» (`Toggle` его не показывает).
struct InclusionCheckbox: NSViewRepresentable {
    let state: SelectionState
    let isEnabled: Bool
    let currentState: @MainActor () -> SelectionState
    let toggle: @MainActor () -> Void

    /// Подсказка и название для VoiceOver у флажка без текста (как у пункта контекстного меню).
    static let toolTip = String(localized: "Include in Commit", table: "UIGit", comment: "Checkbox tooltip in the changes tree")

    @MainActor
    final class Coordinator: NSObject {
        var checkbox: InclusionCheckbox

        init(_ checkbox: InclusionCheckbox) { self.checkbox = checkbox }

        @objc func clicked(_ sender: NSButton) {
            checkbox.toggle()
            // NSButton сам перебирает состояния по кругу; показываем состояние модели.
            sender.state = InclusionCheckbox.controlState(checkbox.currentState())
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSButton {
        let button = NSButton(
            checkboxWithTitle: "", target: context.coordinator, action: #selector(Coordinator.clicked(_:)))
        button.allowsMixedState = true
        button.toolTip = Self.toolTip
        button.setAccessibilityLabel(Self.toolTip)
        button.setContentHuggingPriority(.required, for: .horizontal)
        return button
    }

    func updateNSView(_ button: NSButton, context: Context) {
        context.coordinator.checkbox = self
        button.state = Self.controlState(state)
        button.isEnabled = isEnabled
    }

    static func controlState(_ state: SelectionState) -> NSControl.StateValue {
        switch state {
        case .on: .on
        case .off: .off
        case .mixed: .mixed
        }
    }
}

/// Переключатель общего режима списков файлов.
struct CommitFilesModeBar: View {
    let mode: CommitFileListViewModeModel

    var body: some View {
        FileListModeBar(mode: mode.mode) { mode.toggle() }
    }
}

/// Кнопка-переключатель дерево / плоский список над списком файлов: иконка и подсказка
/// показывают, во что переключит нажатие.
struct FileListModeBar: View {
    let mode: CommitFileListViewMode
    let onToggle: () -> Void

    static func symbol(for mode: CommitFileListViewMode) -> String {
        mode == .tree ? "list.bullet" : "list.bullet.indent"
    }

    static func title(for mode: CommitFileListViewMode) -> String {
        mode == .tree
            ? String(localized: "Show as List", table: "UIGit", comment: "File list mode button")
            : String(localized: "Show as Tree", table: "UIGit", comment: "File list mode button")
    }

    var body: some View {
        HStack {
            Spacer()
            Button(action: onToggle) {
                Image(systemName: Self.symbol(for: mode))
                    .font(.system(size: 11))
                    .foregroundStyle(Color.theme(.textSecondary))
            }
            .buttonStyle(.icon(.fitting(horizontal: 4, vertical: 3)))
            .help(Self.title(for: mode))
            .accessibilityLabel(Self.title(for: mode))
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
    }
}

/// Сворачиваемая строка списка файлов: каталог дерева или группа изменений.
struct DirectoryRow: View {
    let title: String
    var detail = ""
    let tooltip: String
    var isGroup = false
    let isExpanded: Bool
    var checkbox: InclusionCheckbox?
    let onToggle: () -> Void

    static let chevronWidth: CGFloat = 14
    static func indent(depth: Int) -> CGFloat { CGFloat(depth) * 14 }

    var body: some View {
        HStack(spacing: 0) {
            Button(action: onToggle) {
                Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(Color.theme(.textSecondary))
                    .frame(width: Self.chevronWidth)
                    .frame(maxHeight: .infinity)
            }
            .buttonStyle(.icon(.fitting(horizontal: 0, vertical: 0)))
            .accessibilityLabel(
                isExpanded
                    ? String(localized: "Collapse \(title)", table: "UIGit", comment: "Accessibility: collapse folder; argument is the folder name")
                    : String(localized: "Expand \(title)", table: "UIGit", comment: "Accessibility: expand folder; argument is the folder name"))
            checkbox.padding(.trailing, 4)
            if !isGroup {
                Image(systemName: "folder")
                    .font(.system(size: 11))
                    .foregroundStyle(Color.theme(.textSecondary))
                    .padding(.trailing, 6)
            }
            Text(title)
                .font(.system(size: 12, weight: isGroup ? .semibold : .regular))
                .foregroundStyle(Color.theme(.textPrimary))
                .lineLimit(1)
                .truncationMode(.middle)
            if !detail.isEmpty {
                Text(detail)
                    .font(.system(size: 11))
                    .foregroundStyle(Color.theme(.textSecondary))
                    .lineLimit(1)
                    .padding(.leading, 6)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .help(tooltip)
    }
}

/// Строка файла коммита — всегда одна строка: буква статуса, имя (обрезка хвоста),
/// в плоском списке — каталог серым (обрезка начала). Полный путь — в подсказке.
struct FileRow: View {
    let file: CommitFile
    /// Группа панели коммита: неотслеживаемый и конфликтный файлы отмечены по-своему.
    var group: ChangeGroup?
    var showsDirectory = true

    var body: some View {
        HStack(spacing: 6) {
            Text(letter)
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                .foregroundStyle(Color.theme(token))
                .frame(width: 12)
            Text(file.path.fileName)
                .font(.system(size: 12))
                .foregroundStyle(Color.theme(token))
                .lineLimit(1)
                .truncationMode(.tail)
                .layoutPriority(1)
            if showsDirectory {
                Text(Self.directory(of: file.path))
                    .font(.system(size: 11))
                    .foregroundStyle(Color.theme(.textSecondary))
                    .lineLimit(1)
                    .truncationMode(.head)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .help(Self.tooltip(for: file))
    }

    /// Подсказка: полный путь, у переименования и копии — «старый → новый».
    static func tooltip(for file: CommitFile) -> String {
        file.oldPath.map { "\($0.rawValue) → \(file.path.rawValue)" } ?? file.path.rawValue
    }

    /// Каталог файла; пусто для файла в корне.
    static func directory(of path: RepoPath) -> String {
        let parts = path.rawValue.split(separator: "/")
        return parts.count > 1 ? parts.dropLast().joined(separator: "/") : ""
    }

    private var letter: String {
        switch group {
        case .unversioned: return "?"
        case .conflicts: return "!"
        case .changes, nil: break
        }
        return switch file.change {
        case .added: "A"
        case .deleted: "D"
        case .renamed: "R"
        case .copied: "C"
        case .modified: "M"
        }
    }

    private var token: ThemeToken {
        switch group {
        case .unversioned: return .fileStatusUntracked
        case .conflicts: return .fileStatusConflicted
        case .changes, nil: break
        }
        return switch file.change {
        case .added: .fileStatusAdded
        case .deleted: .fileStatusDeleted
        case .renamed, .copied: .fileStatusRenamed
        case .modified: .fileStatusModified
        }
    }
}
