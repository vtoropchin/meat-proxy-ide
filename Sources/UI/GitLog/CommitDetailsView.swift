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

/// Список файлов набора изменений: переключатель дерево / список и сам список. Общий для деталей
/// коммита в Git log, окна Push и панели Pull Requests; состояние — `CommitFileListState`. Двойной щелчок и Enter по файлу
/// вызывают `onOpenFile`, выбор строки — тоже, если `opensOnSelection` (Git log и PR/MR: preview-вкладка);
/// каталог сворачивают шеврон, ←/→, Enter и двойной щелчок.
struct CommitFilesList: View {
    let state: CommitFileListState
    var opensOnSelection = true
    let onOpenFile: (RepoPath) -> Void

    var body: some View {
        VStack(spacing: 0) {
            FileListModeBar(mode: state.mode.mode) { state.mode.toggle() }
            ScrollViewReader { scroll in
                list(isTree: state.mode.mode == .tree, scroll: scroll)
            }
        }
    }

    private func list(isTree: Bool, scroll: ScrollViewProxy) -> some View {
        List(state.rows, selection: Binding(
            get: { state.selectedRow },
            set: { row in
                if let path = state.selectRow(row), opensOnSelection { onOpenFile(path) }
            }
        )) { row in
            rowView(row, isTree: isTree)
                .hoverListRow(isSelected: state.selectedRow == row.id)
                .tag(row.id)
        }
        .contextMenu(forSelectionType: CommitFileRow.ID.self) { _ in
            EmptyView()
        } primaryAction: { rows in
            // Двойной щелчок и Enter: одна строка (выбор одиночный).
            switch rows.first {
            case .file(let path): onOpenFile(path)
            case .directory(let path): state.toggleDirectory(path)
            case nil: break
            }
        }
        .onKeyPress(keys: [.leftArrow, .rightArrow]) { press in
            guard let direction = Self.treeArrow(press.key, modifiers: press.modifiers),
                  let outcome = state.handleTreeArrow(direction)
            else { return .ignored }
            if case .select(let row) = outcome {
                if let path = state.selectRow(row), opensOnSelection { onOpenFile(path) }
                scroll.scrollTo(row)
            }
            return .handled
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
    }

    @ViewBuilder
    private func rowView(_ row: CommitFileRow, isTree: Bool) -> some View {
        switch row.kind {
        case .file(let file):
            FileRow(file: file, showsDirectory: !isTree)
                .padding(.leading, isTree ? DirectoryRow.indent(depth: row.depth) + DirectoryRow.chevronWidth : 0)
        case .directory(let path, let title, let isExpanded):
            DirectoryRow(title: title, path: path, isExpanded: isExpanded) { state.toggleDirectory(path) }
                .padding(.leading, DirectoryRow.indent(depth: row.depth))
        }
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

/// Строка каталога в дереве файлов коммита.
struct DirectoryRow: View {
    let title: String
    let path: String
    let isExpanded: Bool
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
            Image(systemName: "folder")
                .font(.system(size: 11))
                .foregroundStyle(Color.theme(.textSecondary))
                .padding(.trailing, 6)
            Text(title)
                .font(.system(size: 12))
                .foregroundStyle(Color.theme(.textPrimary))
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .help(path)
    }
}

/// Строка файла коммита — всегда одна строка: буква статуса, имя (обрезка хвоста),
/// в плоском списке — каталог серым (обрезка начала). Полный путь — в подсказке.
struct FileRow: View {
    let file: CommitFile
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
        switch file.change {
        case .added: "A"
        case .deleted: "D"
        case .renamed: "R"
        case .copied: "C"
        case .modified: "M"
        }
    }

    private var token: ThemeToken {
        switch file.change {
        case .added: .fileStatusAdded
        case .deleted: .fileStatusDeleted
        case .renamed, .copied: .fileStatusRenamed
        case .modified: .fileStatusModified
        }
    }
}
