import Core
import SwiftUI

/// Ветка в статус-баре: по клику открывает попап веток. Ошибки операций с ветками
/// (из попапа и из команд меню) показываются отсюда диалогом окна.
struct BranchStatusButton: View {
    @Bindable var branches: BranchesModel
    let text: BranchStatusText
    @State private var isPresented = false

    var body: some View {
        Button {
            isPresented.toggle()
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "arrow.triangle.branch").font(.system(size: 11))
                Text(text.branch).lineLimit(1).truncationMode(.middle)
            }
        }
        .buttonStyle(.icon(.fitting(horizontal: 4, vertical: 2)))
        .help("Git branches")
        .popover(isPresented: $isPresented, arrowEdge: .top) {
            BranchesPopover(model: branches) { action in
                if action.closesPopover { isPresented = false }
                Task {
                    await action.run(on: branches)
                    // Диалог ошибки показывается от кнопки ветки: попап не должен его перекрывать.
                    if branches.failure != nil || branches.unmergedBranch != nil { isPresented = false }
                }
            }
        }
        .alert(
            branches.failure?.title ?? "", isPresented: failurePresented, presenting: branches.failure
        ) { _ in
            Button("OK") { branches.dismissFailure() }
        } message: { failure in
            Text(failure.details.isEmpty ? failure.explanation : "\(failure.explanation)\n\n\(failure.details)")
        }
        .alert(
            "Branch \(branches.unmergedBranch?.name ?? "") is not fully merged", isPresented: unmergedPresented,
            presenting: branches.unmergedBranch
        ) { entry in
            Button("Delete Anyway", role: .destructive) { Task { await branches.delete(entry, force: true) } }
            Button("Cancel", role: .cancel) { branches.dismissUnmergedBranch() }
        } message: { _ in
            Text("Its commits will be lost unless another branch contains them.")
        }
    }

    private var failurePresented: Binding<Bool> {
        Binding(get: { branches.failure != nil }, set: { if !$0 { branches.dismissFailure() } })
    }

    private var unmergedPresented: Binding<Bool> {
        Binding(get: { branches.unmergedBranch != nil }, set: { if !$0 { branches.dismissUnmergedBranch() } })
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
