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

    /// Закрывает ли действие попап. Update, Push и Fetch выполняются при открытом попапе
    /// (ход операции виден в нём); действия над веткой и формы закрывают его.
    var closesPopover: Bool {
        switch self {
        case .fetch, .update, .push: false
        default: true
        }
    }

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
/// локальные и remote-ветки; у каждой ветки — меню действий. Одна выбранная строка
/// (`BranchSelection`): при открытии — текущая ветка, её двигают курсор мыши и ↑/↓ в поле
/// поиска; Enter или щелчок открывают меню действий выбранной ветки.
struct BranchesPopover: View {
    @Bindable var model: BranchesModel
    /// Выполнить действие; попап закрывается, если `closesPopover`.
    let perform: (BranchesPopoverAction) -> Void
    @State var mode: BranchesPopoverMode = .list
    @State private var selection: BranchSelection?
    @State private var anchors = BranchRowAnchors()
    @FocusState private var searchFocused: Bool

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
                .noFocusRing()
                .focused($searchFocused)
                .onKeyPress(.upArrow) { move(by: -1) }
                .onKeyPress(.downArrow) { move(by: 1) }
                .onSubmit {
                    if let entry = selection?.selected(in: model.list) { showMenu(for: entry) }
                }
            HStack(spacing: 4) {
                actionButton("Update", "arrow.down.to.line", help: "Update (⌘T)") { perform(.update) }
                actionButton("Push", "arrow.up.to.line", help: "Push (⇧⌘K)") { perform(.push) }
                actionButton("Fetch", "arrow.triangle.2.circlepath", help: "Fetch") { perform(.fetch) }
                BranchActivityView(branches: model)
                    .font(.system(size: 11))
                    .foregroundStyle(Color.theme(.textSecondary))
                Spacer(minLength: 4)
                actionButton("New Branch…", "plus", help: "New Branch…") {
                    mode = .newBranch(startPoint: nil)
                }
            }
            .disabled(model.isBusy)
            Divider()
            ScrollViewReader { proxy in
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
                .frame(height: 360)  // высота списка постоянна: попап не прыгает при фильтре
                .onChange(of: selection?.selectedID) { _, id in
                    if let id { proxy.scrollTo(id) }
                }
            }
        }
        .padding(10)
        .onAppear {
            selection = BranchSelection(in: branches)
            searchFocused = true
        }
        .onChange(of: branches) { _, list in
            selection?.reconcile(with: list)
        }
    }

    private func move(by offset: Int) -> KeyPress.Result {
        let list = model.list
        var next = selection ?? BranchSelection(in: list)
        next.move(by: offset, in: list)
        selection = next
        return .handled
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
                // Курсор и стрелки двигают одну подсветку: наведение выбирает строку.
                BranchRow(
                    entry: entry, isSelected: selection?.selectedID == entry.id,
                    onHoverChange: { inside in
                        if inside { selection?.select(entry) }
                    })
                    .background(BranchRowAnchor(id: entry.id, anchors: anchors))
                    .id(entry.id)
                    .onTapGesture {
                        selection?.select(entry)
                        showMenu(for: entry)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAddTraits(selection?.selectedID == entry.id ? .isSelected : [])
                    .accessibilityAction { showMenu(for: entry) }
            }
        }
    }

    /// Меню действий под строкой ветки; пункты — `BranchMenuItem.items`.
    private func showMenu(for entry: BranchEntry) {
        guard !model.isBusy else { return }
        let items = BranchMenuItem.items(for: entry, current: model.currentBranch)
        let menu = BranchMenuItem.menu(items) { command in
            switch command {
            case .perform(let action): perform(action)
            case .show(let next): mode = next
            }
        }
        // Меню открывается после обработки события: отслеживание меню — вложенный цикл событий.
        DispatchQueue.main.async {
            guard let view = anchors.view(for: entry.id), view.window != nil else { return }
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: view.isFlipped ? view.bounds.maxY : 0), in: view)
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
            Image(systemName: symbol)
        }
        .buttonStyle(.icon(.fitting(horizontal: 6, vertical: 3)))
        .help(help)
        .accessibilityLabel(title)
    }
}

/// Строка ветки: значок (у текущей — галочка), имя, ahead/behind.
struct BranchRow: View {
    let entry: BranchEntry
    /// Выбранная строка (курсор мыши или стрелки) подсвечивается.
    var isSelected = false
    var onHoverChange: (Bool) -> Void = { _ in }

    var body: some View {
        HoverRow(isSelected: isSelected, cornerRadius: 4, highlightsHover: false, onHoverChange: onHoverChange) { _ in row }
    }

    private var row: some View {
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
                .noFocusRing()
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
