import Core
import SwiftUI

/// Детали выбранного коммита: сообщение, автор, хэши, файлы. Выбор файла (щелчок, стрелки)
/// открывает его дифф в центральной области; двойной щелчок и Enter — тоже (уже показанный
/// дифф только выбирается, закрытая вкладка открывается снова). Щелчок по уже выбранной строке
/// выбор не меняет: закрытую вкладку того же файла открывают двойной щелчок или Enter.
/// Фокус списку по щелчку отдаёт `FileListFocusRecognizer` (подключает панель).
struct CommitDetailsView: View {
    let model: GitLogModel
    let onOpenFile: (ObjectID, RepoPath) -> Void

    @State private var selectedPath: RepoPath?

    var body: some View {
        Group {
            if let details = model.details {
                content(details)
            } else {
                Text("Select a commit")
                    .font(.system(size: 12))
                    .foregroundStyle(Color.theme(.textDisabled))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Color.theme(.panelBackground))
        .onChange(of: model.details?.commit.id) {
            selectedPath = nil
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
                        Text("Parents: " + commit.parents.map { $0.short() }.joined(separator: ", "))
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
            message(error.message.isEmpty ? "Cannot load files" : error.message)
        } else if let files = details.files {
            if files.isEmpty {
                message("No changed files")
            } else {
                List(files, selection: Binding(
                    get: { selectedPath },
                    set: { path in
                        selectedPath = path
                        if let path { onOpenFile(details.commit.id, path) }
                    }
                )) { file in
                    FileRow(file: file).tag(file.path)
                }
                .contextMenu(forSelectionType: RepoPath.self) { _ in
                    EmptyView()
                } primaryAction: { paths in
                    // Двойной щелчок и Enter: одна строка (выбор одиночный).
                    guard let path = paths.first else { return }
                    onOpenFile(details.commit.id, path)
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
            }
        } else {
            message("Loading…")
        }
    }

    private func message(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 12))
            .foregroundStyle(Color.theme(.textDisabled))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Строка файла коммита — всегда одна строка: буква статуса, имя (обрезка хвоста),
/// каталог серым (обрезка начала). Полный путь — в подсказке.
struct FileRow: View {
    let file: CommitFile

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
            Text(Self.directory(of: file.path))
                .font(.system(size: 11))
                .foregroundStyle(Color.theme(.textSecondary))
                .lineLimit(1)
                .truncationMode(.head)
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
