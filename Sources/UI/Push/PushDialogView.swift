import AppKit
import Core
import SwiftUI

/// Содержимое окна Push Commits: слева строка «ветка → remote : ветка назначения» и исходящие
/// коммиты, справа файлы выбранного коммита (или всей ветки) и полное сообщение коммита, внизу
/// теги, ошибка и кнопки Cancel / Push (стрелка у Push — Force Push).
struct PushDialogView: View {
    @Bindable var model: PushDialogModel
    let openFile: (RepoPath) -> Void
    let forcePush: () -> Void
    let cancel: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            if let failure = model.loadFailure {
                message(failure.explanation + (failure.details.isEmpty ? "" : "\n\n" + failure.details))
            } else {
                HSplitView {
                    PushCommitsPane(model: model).frame(minWidth: 300, idealWidth: 420)
                    PushFilesPane(model: model, openFile: openFile).frame(minWidth: 280, idealWidth: 520)
                }
            }
            Divider().overlay(Color.theme(.separator))
            if let failure = model.failure { PushFailureBar(failure: failure) { model.dismissFailure() } }
            footer
        }
        .background(Color.theme(.panelBackground))
    }

    private var footer: some View {
        HStack(spacing: 10) {
            Toggle(isOn: Binding(get: { model.settings.tags.isEnabled }, set: { model.settings.tags.isEnabled = $0 })) {
                Text("Push tags", tableName: "UIGit", comment: "Push window checkbox")
            }
            .toggleStyle(.checkbox)
            Picker(selection: Binding(get: { model.settings.tags.mode }, set: { model.settings.tags.mode = $0 })) {
                Text("All", tableName: "UIGit", comment: "Push tags option: all tags").tag(PushTagsMode.all)
                Text("Current Branch", tableName: "UIGit", comment: "Push tags option: tags of the pushed commits").tag(PushTagsMode.currentBranch)
            } label: {
                EmptyView()
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .fixedSize()
            .disabled(!model.settings.tags.isEnabled)
            Spacer()
            if model.isPushing || model.isLoading {
                ProgressView().controlSize(.small)
            }
            Button(String(localized: "Cancel", table: "UIGit", comment: "Button"), action: cancel)
                .keyboardShortcut(.cancelAction)
                .disabled(model.isPushing)
            PushButtons(
                canPush: model.canPush, canForcePush: model.canForcePush,
                forceBlockedReason: model.forcePushBlockedReason,
                push: { Task { await model.push() } }, forcePush: forcePush)
                .fixedSize()
        }
        .padding(10)
    }

    private func message(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 12))
            .foregroundStyle(Color.theme(.textSecondary))
            .multilineTextAlignment(.center)
            .padding(20)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Левая часть: строка ветки и список исходящих коммитов.
struct PushCommitsPane: View {
    @Bindable var model: PushDialogModel

    var body: some View {
        VStack(spacing: 0) {
            branchRow
            Divider().overlay(Color.theme(.separator))
            if let warning = model.behindWarning {
                Label(warning, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(Color.theme(.statusWarning))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
            }
            if model.nothingToPush {
                Text("Nothing to push", tableName: "UIGit", comment: "Push window empty state")
                    .font(.system(size: 12))
                    .foregroundStyle(Color.theme(.textDisabled))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                commitList
            }
            if model.isTruncated {
                let limit = PushCommitRange.limit
                Text("Showing the first \(limit) commits", tableName: "UIGit", comment: "Push window note; argument is the commit limit (plural)")
                    .font(.system(size: 11))
                    .foregroundStyle(Color.theme(.textSecondary))
                    .padding(6)
            }
        }
    }

    /// «<ветка> → <remote> : <ветка назначения>» — выбор строки показывает файлы всей ветки.
    private var branchRow: some View {
        HStack(spacing: 6) {
            Text(model.branchName)
                .font(.system(size: 12, weight: .semibold))
                .lineLimit(1)
                .truncationMode(.middle)
            Text(verbatim: "→").foregroundStyle(Color.theme(.textSecondary))
            if model.remotes.count > 1 {
                Picker(selection: Binding(get: { model.remote }, set: { model.selectRemote($0) })) {
                    ForEach(model.remotes) { Text($0.name).tag($0.name) }
                } label: {
                    EmptyView()
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .fixedSize()
                .disabled(model.isPushing)
            } else {
                Text(model.remote).font(.system(size: 12))
            }
            Text(verbatim: ":").foregroundStyle(Color.theme(.textSecondary))
            TextField(String(localized: "Branch", table: "UIGit", comment: "Push window: target branch field placeholder"), text: $model.targetBranch)
                .textFieldStyle(.roundedBorder)
                .noFocusRing()
                .disabled(model.isPushing)
                .help(model.targetProblem ?? String(localized: "Branch on the remote to push to", table: "UIGit", comment: "Tooltip of the target branch field"))
                .accessibilityLabel(String(localized: "Target branch", table: "UIGit", comment: "Accessibility label of the target branch field"))
            if !model.targetExists, !model.isLoading, model.targetProblem == nil {
                Text("New", tableName: "UIGit", comment: "Push window: the target branch does not exist on the remote yet")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Color.theme(.accentForeground))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1)
                    .background(Color.theme(.accent), in: Capsule())
            }
            Spacer(minLength: 0)
            if model.targetProblem != nil {
                Image(systemName: "exclamationmark.circle.fill")
                    .foregroundStyle(Color.theme(.statusError))
                    .help(model.targetProblem ?? "")
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(model.selection == .branch ? Color.theme(.selectionBackground) : Color.clear)
        .contentShape(Rectangle())
        .onTapGesture { model.select(.branch) }
    }

    private var commitList: some View {
        List(
            model.commits,
            selection: Binding(
                get: { if case .commit(let id) = model.selection { id } else { nil } },
                set: { if let id = $0 { model.select(.commit(id)) } })
        ) { commit in
            Text(commit.subject)
                .font(.system(size: 12))
                .foregroundStyle(Color.theme(.textPrimary))
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
                .help(Self.tooltip(for: commit))
                .hoverListRow(isSelected: model.selection == .commit(commit.id))
                .tag(commit.id)
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
    }

    /// Автор, дата и короткий хэш.
    static func tooltip(for commit: Commit) -> String {
        "\(commit.author.name) <\(commit.author.email)>\n\(LogFormatting.fullDate(commit.author.timestamp))\n\(commit.id.short())"
    }
}

/// Правая часть: файлы выбранного коммита (или всей ветки) и полное сообщение коммита.
struct PushFilesPane: View {
    let model: PushDialogModel
    let openFile: (RepoPath) -> Void

    var body: some View {
        VStack(spacing: 0) {
            files
            if let commit = model.selectedCommit {
                Divider().overlay(Color.theme(.separator))
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(commit.subject)
                            .font(.system(size: 13, weight: .semibold))
                        if !commit.body.isEmpty { Text(commit.body).font(.system(size: 12)) }
                        Text(PushCommitsPane.tooltip(for: commit))
                            .font(.system(size: 11))
                            .foregroundStyle(Color.theme(.textSecondary))
                    }
                    .foregroundStyle(Color.theme(.textPrimary))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
                }
                .frame(maxHeight: 180)
            }
        }
    }

    @ViewBuilder
    private var files: some View {
        if model.commits.isEmpty {
            placeholder("")
        } else if let error = model.filesError {
            placeholder(error.message.isEmpty ? String(localized: "Cannot load files", table: "UIGit", comment: "Commit details error") : error.message)
        } else if let files = model.files.files {
            if files.isEmpty {
                placeholder(String(localized: "No changed files", table: "UIGit", comment: "Commit details empty state"))
            } else {
                CommitFilesList(state: model.files, opensOnSelection: false, onOpenFile: openFile)
            }
        } else {
            placeholder(String(localized: "Loading…", table: "UIGit", comment: "Commit details loading"))
        }
    }

    private func placeholder(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 12))
            .foregroundStyle(Color.theme(.textDisabled))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Отказ push или другая ошибка git: текст git виден в окне, окно остаётся открытым.
struct PushFailureBar: View {
    let failure: GitFailureMessage
    let dismiss: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "xmark.octagon.fill").foregroundStyle(Color.theme(.statusError))
            VStack(alignment: .leading, spacing: 2) {
                Text(failure.title).font(.system(size: 12, weight: .semibold))
                Text(failure.explanation).font(.system(size: 12))
                if !failure.details.isEmpty {
                    Text(failure.details)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(Color.theme(.textSecondary))
                        .lineLimit(4)
                        .help(failure.details)
                }
            }
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            Button(action: dismiss) {
                Image(systemName: "xmark").font(.system(size: 10))
            }
            .buttonStyle(.icon(.fitting(horizontal: 4, vertical: 4)))
            .accessibilityLabel(String(localized: "Dismiss", table: "UIGit", comment: "Accessibility label of the close button of an error bar"))
        }
        .foregroundStyle(Color.theme(.textPrimary))
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
    }
}

/// Кнопки Force Push… и Push. На AppKit: Push — кнопка по умолчанию (Return), которая не забирает Return
/// у списков окна (`PushDefaultButton`).
struct PushButtons: NSViewRepresentable {
    let canPush: Bool
    let canForcePush: Bool
    let forceBlockedReason: String?
    let push: () -> Void
    let forcePush: () -> Void

    func makeNSView(context: Context) -> PushButtonsView { PushButtonsView() }

    func updateNSView(_ view: PushButtonsView, context: Context) {
        view.canPush = canPush
        view.canForcePush = canForcePush
        view.forceBlockedReason = forceBlockedReason
        view.onPush = push
        view.onForcePush = forcePush
    }
}

@MainActor
/// Кнопка по умолчанию, которая не забирает Return у списков окна: Enter по файлу открывает дифф,
/// а не отправляет push.
final class PushDefaultButton: NSButton {
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        var view = window?.firstResponder as? NSView
        while let current = view {
            if current is NSTableView { return false }
            view = current.superview
        }
        return super.performKeyEquivalent(with: event)
    }
}

/// Две отдельные кнопки: Force Push… (подтверждение — у вызывающего, `onForcePush`) и Push (без подтверждения).
/// У защищённой ветки Force Push… недоступна, подсказка — причина.
final class PushButtonsView: NSStackView {
    let pushButton = PushDefaultButton(title: String(localized: "Push", table: "UIGit", comment: "Push window button"), target: nil, action: nil)
    let forceButton = NSButton(title: String(localized: "Force Push…", table: "UIGit", comment: "Push window button"), target: nil, action: nil)
    var onPush: () -> Void = {}
    var onForcePush: () -> Void = {}
    var canPush = false { didSet { pushButton.isEnabled = canPush } }
    var canForcePush = false { didSet { forceButton.isEnabled = canForcePush } }
    var forceBlockedReason: String? { didSet { forceButton.toolTip = forceBlockedReason } }

    init() {
        super.init(frame: .zero)
        orientation = .horizontal
        spacing = 8
        forceButton.bezelStyle = .push
        forceButton.target = self
        forceButton.action = #selector(forcePushClicked)
        pushButton.bezelStyle = .push
        pushButton.keyEquivalent = "\r"
        pushButton.target = self
        pushButton.action = #selector(pushClicked)
        pushButton.setAccessibilityLabel(String(localized: "Push", table: "UIGit", comment: "Push window button"))
        addArrangedSubview(forceButton)
        addArrangedSubview(pushButton)
        pushButton.isEnabled = false
        forceButton.isEnabled = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    @objc private func pushClicked() { onPush() }

    @objc private func forcePushClicked() { onForcePush() }
}
