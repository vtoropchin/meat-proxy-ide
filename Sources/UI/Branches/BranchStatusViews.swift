import Core
import SwiftUI

/// Иконка и имя ветки: одинаковы у кнопки в статус-баре и у кнопки в заголовке окна.
struct BranchButtonLabel: View {
    static let icon = PanelIcon.octicon(.gitCommit)

    let text: BranchStatusText
    var iconSize: CGFloat = 11
    /// Шрифт, по метрикам которого имя ставится по центру оптически; `nil` — обычная раскладка.
    var opticalFont: NSFont?

    var body: some View {
        HStack(spacing: 4) {
            PanelIconView(icon: Self.icon, size: iconSize).accessibilityHidden(true)
            if let opticalFont {
                OpticallyCentered(font: opticalFont) { name }
            } else {
                name
            }
        }
    }

    private var name: some View {
        Text(text.branch).lineLimit(1).truncationMode(.middle)
    }
}

/// Попап веток у кнопки — общий для статус-бара и заголовка окна.
private struct BranchesPopoverPresenter: ViewModifier {
    let branches: BranchesModel
    @Binding var isPresented: Bool
    let arrowEdge: Edge

    func body(content: Content) -> some View {
        content.popover(isPresented: $isPresented, arrowEdge: arrowEdge) {
            BranchesPopover(model: branches) { action in
                if action.closesPopover { isPresented = false }
                Task {
                    await action.run(on: branches)
                    // Диалог ошибки показывает кнопка ветки в статус-баре: попап не должен его перекрывать.
                    if branches.failure != nil || branches.unmergedBranch != nil { isPresented = false }
                }
            }
        }
    }
}

extension View {
    func branchesPopover(_ branches: BranchesModel, isPresented: Binding<Bool>, arrowEdge: Edge) -> some View {
        modifier(BranchesPopoverPresenter(branches: branches, isPresented: isPresented, arrowEdge: arrowEdge))
    }
}

/// Ветка в статус-баре: по клику открывает попап веток. Ошибки операций с ветками
/// (из обоих попапов и из команд меню) показываются отсюда диалогом окна; вторая кнопка
/// ветки алертов не вешает, иначе на одну ошибку было бы два диалога.
struct BranchStatusButton: View {
    @Bindable var branches: BranchesModel
    let text: BranchStatusText
    @State private var isPresented = false

    var body: some View {
        Button {
            isPresented.toggle()
        } label: {
            BranchButtonLabel(text: text)
        }
        .buttonStyle(.icon(.fitting(horizontal: 4, vertical: 2)))
        .help(String(localized: "Git branches", table: "UIGit", comment: "Branch widget tooltip"))
        .branchesPopover(branches, isPresented: $isPresented, arrowEdge: .top)
        .alert(
            branches.failure?.title ?? "", isPresented: failurePresented, presenting: branches.failure
        ) { _ in
            Button(String(localized: "OK", table: "UIGit", comment: "Alert button")) { branches.dismissFailure() }
        } message: { failure in
            Text(failure.details.isEmpty ? failure.explanation : "\(failure.explanation)\n\n\(failure.details)")
        }
        .alert(
            String(localized: "Branch \(branches.unmergedBranch?.name ?? "") is not fully merged", table: "UIGit", comment: "Alert title; argument is the branch name"), isPresented: unmergedPresented,
            presenting: branches.unmergedBranch
        ) { entry in
            Button(String(localized: "Delete Anyway", table: "UIGit", comment: "Alert button"), role: .destructive) { Task { await branches.delete(entry, force: true) } }
            Button(String(localized: "Cancel", table: "UIGit", comment: "Alert button"), role: .cancel) { branches.dismissUnmergedBranch() }
        } message: { _ in
            Text("Its commits will be lost unless another branch contains them.", tableName: "UIGit", comment: "Alert message")
        }
    }

    private var failurePresented: Binding<Bool> {
        Binding(get: { branches.failure != nil }, set: { if !$0 { branches.dismissFailure() } })
    }

    private var unmergedPresented: Binding<Bool> {
        Binding(get: { branches.unmergedBranch != nil }, set: { if !$0 { branches.dismissUnmergedBranch() } })
    }
}

/// Ветка в заголовке окна проекта: та же метка и тот же попап, открывается под кнопкой.
struct BranchTitleButton: View {
    let repository: Repository
    let branches: BranchesModel
    @State private var isPresented = false

    var body: some View {
        Button {
            isPresented.toggle()
        } label: {
            HStack(spacing: 5) {
                BranchButtonLabel(
                    text: BranchStatusText(status: repository.status), iconSize: 13,
                    opticalFont: .systemFont(ofSize: 13))
                    .frame(maxWidth: 220)
                    .fixedSize()
                TitleChevron()
            }
            .font(.system(size: 13))
            .foregroundStyle(Color.theme(.textPrimary))
        }
        .buttonStyle(.icon(.fitting(horizontal: 6, vertical: 4), cornerRadius: 6))
        .help(String(localized: "Git branches", table: "UIGit", comment: "Branch widget tooltip"))
        .branchesPopover(branches, isPresented: $isPresented, arrowEdge: .bottom)
    }
}

/// Идущая операция с ветками («Pushing…») или результат последней; результат гаснет сам.
struct BranchActivityView: View {
    let branches: BranchesModel

    var body: some View {
        if let activity = branches.activity {
            HStack(spacing: 4) {
                ProgressView().controlSize(.mini)
                Text(activity).lineLimit(1)
            }
        } else if let notice = branches.notice {
            Text(notice)
                .lineLimit(1)
                .truncationMode(.tail)
                .foregroundStyle(Color.theme(.statusSuccess))
                .task(id: notice) {
                    try? await Task.sleep(for: .seconds(8))
                    if branches.notice == notice { branches.dismissNotice() }
                }
        }
    }
}
