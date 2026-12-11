import Core
import SwiftUI

/// Что показывает попап веток: список или форма действия над веткой.
enum BranchesPopoverMode: Equatable {
    case list
    /// Новая ветка от `startPoint` (`nil` — от HEAD).
    case newBranch(startPoint: BranchEntry?)
    case rename(BranchEntry)
    case confirmDelete(BranchEntry)
}

/// Действие из попапа: модель выполняет его после закрытия попапа.
enum BranchesPopoverAction {
    case checkout(BranchEntry)
    case create(name: String, startPoint: BranchEntry?, checkout: Bool)
    case rename(BranchEntry, to: String)
    case delete(BranchEntry)
    case merge(BranchEntry)
    case rebase(BranchEntry)
    case fetch
    case update
    case push

    @MainActor
    func run(on model: BranchesModel) async {
        switch self {
        case .checkout(let entry): await model.checkout(entry)
        case .create(let name, let startPoint, let checkout): await model.createBranch(name, from: startPoint, checkout: checkout)
        case .rename(let entry, let name): await model.rename(entry, to: name)
        case .delete(let entry): await model.delete(entry)
        case .merge(let entry): await model.mergeIntoCurrent(entry)
        case .rebase(let entry): await model.rebaseCurrent(onto: entry)
        case .fetch: await model.fetch()
        case .update: await model.updateProject()
        case .push: await model.push()
        }
    }
}

/// Попап веток (как Git Branches в JetBrains): поиск, Update/Push/Fetch/New Branch,
/// локальные и remote-ветки; у каждой ветки — меню действий.
struct BranchesPopover: View {
    @Bindable var model: BranchesModel
    /// Закрыть попап и выполнить действие.
    let perform: (BranchesPopoverAction) -> Void
    @State var mode: BranchesPopoverMode = .list

    var body: some View {
        Group {
            switch mode {
            case .list: list
            case .newBranch(let startPoint):
                BranchNameForm(
                    title: startPoint.map { "New branch from \($0.name)" } ?? "New branch",
                    initialName: "", confirmTitle: "Create", showsCheckout: true,
                    problem: { model.problem(withNewName: $0) },
                    cancel: { mode = .list },
                    confirm: { name, checkout in perform(.create(name: name, startPoint: startPoint, checkout: checkout)) })
            case .rename(let entry):
                BranchNameForm(
                    title: "Rename \(entry.name)", initialName: entry.name, confirmTitle: "Rename", showsCheckout: false,
                    problem: { model.problem(withNewName: $0, renaming: entry) },
                    cancel: { mode = .list },
                    confirm: { name, _ in perform(.rename(entry, to: name)) })
            case .confirmDelete(let entry):
                confirmDelete(entry)
            }
        }
        .frame(width: 340)
        .background(Color.theme(.panelBackground))
    }

    private var list: some View {
        let branches = model.list
        return VStack(alignment: .leading, spacing: 6) {
            TextField("Search branches", text: $model.filter)
                .textFieldStyle(.roundedBorder)
            HStack(spacing: 4) {
                actionButton("Update", "arrow.down.to.line", help: "Update Project (⌘T)") { perform(.update) }
                actionButton("Push", "arrow.up.to.line", help: "Push (⇧⌘K)") { perform(.push) }
                actionButton("Fetch", "arrow.triangle.2.circlepath", help: "Fetch all remotes") { perform(.fetch) }
                Spacer()
                actionButton("New Branch…", "plus", help: "New branch from the current HEAD") {
                    mode = .newBranch(startPoint: nil)
                }
            }
            .disabled(model.isBusy)
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if branches.isEmpty {
                        Text(model.filter.isEmpty ? "No branches" : "No matching branches")
                            .foregroundStyle(Color.theme(.textSecondary))
                            .padding(6)
                    }
                    section("Local", branches.local)
                    section("Remote", branches.remote)
                }
            }
            .frame(maxHeight: 360)
        }
        .padding(10)
    }

    @ViewBuilder
    private func section(_ title: String, _ entries: [BranchEntry]) -> some View {
        if !entries.isEmpty {
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Color.theme(.textSecondary))
                .padding(.horizontal, 6)
                .padding(.top, 6)
                .padding(.bottom, 2)
            ForEach(entries) { entry in
                Menu {
                    menuItems(for: entry)
                } label: {
                    BranchRow(entry: entry)
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .disabled(model.isBusy)
            }
        }
    }

    @ViewBuilder
    private func menuItems(for entry: BranchEntry) -> some View {
        let current = model.currentBranch
        if !entry.isCurrent {
            Button("Checkout") { perform(.checkout(entry)) }
        }
        Button("New Branch from '\(entry.name)'…") { mode = .newBranch(startPoint: entry) }
        if !entry.isCurrent, let current {
            Divider()
            Button("Merge '\(entry.name)' into '\(current)'") { perform(.merge(entry)) }
            Button("Rebase '\(current)' onto '\(entry.name)'") { perform(.rebase(entry)) }
        }
        Divider()
        if entry.kind == .local {
            Button("Rename…") { mode = .rename(entry) }
        }
        if !entry.isCurrent {
            Button("Delete…") { mode = .confirmDelete(entry) }
        }
    }

    private func confirmDelete(_ entry: BranchEntry) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Delete \(entry.isRemote ? "remote branch" : "branch") \(entry.name)?")
                .font(.system(size: 13, weight: .semibold))
            if entry.isRemote {
                Text("The branch will be deleted on the remote.")
                    .foregroundStyle(Color.theme(.textSecondary))
            }
            HStack {
                Spacer()
                Button("Cancel") { mode = .list }.keyboardShortcut(.cancelAction)
                Button("Delete") { perform(.delete(entry)) }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(12)
    }

    private func actionButton(_ title: String, _ symbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol).labelStyle(.titleAndIcon)
        }
        .buttonStyle(.icon(.fitting(horizontal: 6, vertical: 3)))
        .help(help)
    }
}

/// Строка ветки: значок, имя, ahead/behind.
struct BranchRow: View {
    let entry: BranchEntry

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: entry.isCurrent ? "checkmark" : entry.isRemote ? "cloud" : "arrow.triangle.branch")
                .frame(width: 14)
                .foregroundStyle(Color.theme(entry.isCurrent ? .accent : .textSecondary))
            Text(entry.name)
                .fontWeight(entry.isCurrent ? .semibold : .regular)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 8)
            if let sync = entry.syncText {
                Text(sync).foregroundStyle(Color.theme(.textSecondary))
            }
            if entry.ref.upstreamGone {
                Text("gone").foregroundStyle(Color.theme(.statusWarning)).help("The upstream branch was deleted")
            }
        }
        .font(.system(size: 12))
        .foregroundStyle(Color.theme(.textPrimary))
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .contentShape(Rectangle())
    }
}

/// Форма имени ветки (новая, переименование): проверка имени сразу при вводе.
struct BranchNameForm: View {
    let title: String
    let confirmTitle: String
    let showsCheckout: Bool
    let problem: (String) -> String?
    let cancel: () -> Void
    let confirm: (String, Bool) -> Void
    @State private var name: String
    @State private var checkout = true

    init(
        title: String, initialName: String, confirmTitle: String, showsCheckout: Bool,
        problem: @escaping (String) -> String?, cancel: @escaping () -> Void, confirm: @escaping (String, Bool) -> Void
    ) {
        self.title = title
        self.confirmTitle = confirmTitle
        self.showsCheckout = showsCheckout
        self.problem = problem
        self.cancel = cancel
        self.confirm = confirm
        _name = State(initialValue: initialName)
    }

    var body: some View {
        let issue = problem(name)
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.system(size: 13, weight: .semibold)).lineLimit(1).truncationMode(.middle)
            TextField("Branch name", text: $name)
                .textFieldStyle(.roundedBorder)
                .onSubmit { if issue == nil { confirm(name, checkout) } }
            if let issue, !name.isEmpty {
                Text(issue).font(.system(size: 11)).foregroundStyle(Color.theme(.statusError))
            }
            if showsCheckout {
                Toggle("Checkout branch", isOn: $checkout)
            }
            HStack {
                Spacer()
                Button("Cancel", action: cancel).keyboardShortcut(.cancelAction)
                Button(confirmTitle) { confirm(name, checkout) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(issue != nil)
            }
        }
        .padding(12)
    }
}
