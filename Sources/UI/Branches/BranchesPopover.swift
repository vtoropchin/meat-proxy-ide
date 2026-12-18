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

    /// Закрывает ли действие попап. Update и Fetch выполняются при открытом попапе
    /// (ход операции виден в нём); действия над веткой, формы и Push (открывает окно) закрывают его.
    var closesPopover: Bool {
        switch self {
        case .fetch, .update: false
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
        case .push: if !(await model.push()) { NSSound.beep() }
        }
    }
}

/// Попап веток (как Git Branches в JetBrains): поиск, Update/Push/Fetch/New Branch,
/// локальные и remote-ветки деревом папок по `/` в имени; у каждой ветки — меню действий.
/// Одна выбранная строка (`BranchSelection`): при открытии — текущая ветка, её двигают курсор
/// мыши и ↑/↓ в поле поиска, →/← ходят по дереву как в дереве файлов (пока поиск пуст); Enter или
/// щелчок открывают меню действий ветки, у папки — переключают раскрытие.
struct BranchesPopover: View {
    @Bindable var model: BranchesModel
    /// Выполнить действие; попап закрывается, если `closesPopover`.
    let perform: (BranchesPopoverAction) -> Void
    @State var mode: BranchesPopoverMode = .list
    @State private var selection: BranchSelection?
    @State private var hoveredID: String?
    @State private var hoverGate = PopoverHoverGate()
    @State private var anchors = BranchRowAnchors()
    @FocusState private var searchFocused: Bool

    var body: some View {
        Group {
            switch mode {
            case .list: list
            case .newBranch(let startPoint):
                BranchNameForm(
                    title: startPoint.map { String(localized: "New branch from \($0.name)", table: "UIGit", comment: "Branch form title; argument is the start branch") }
                        ?? String(localized: "New branch", table: "UIGit", comment: "Branch form title"),
                    initialName: "", confirmTitle: String(localized: "Create", table: "UIGit", comment: "Branch form confirm button"), showsCheckout: true,
                    problem: { model.problem(withNewName: $0) },
                    cancel: { mode = .list },
                    confirm: { name, checkout in perform(.create(name: name, startPoint: startPoint, checkout: checkout)) })
            case .rename(let entry):
                BranchNameForm(
                    title: String(localized: "Rename \(entry.name)", table: "UIGit", comment: "Branch form title; argument is the branch name"), initialName: entry.name, confirmTitle: String(localized: "Rename", table: "UIGit", comment: "Branch form confirm button"), showsCheckout: false,
                    problem: { model.problem(withNewName: $0, renaming: entry) },
                    cancel: { mode = .list },
                    confirm: { name, _ in perform(.rename(entry, to: name)) })
            case .confirmDelete(let entry):
                confirmDelete(entry)
            }
        }
        .popoverListFrame()
    }

    private var list: some View {
        let sections = model.sections
        let rows = sections.flatMap(\.rows)
        return VStack(alignment: .leading, spacing: PopoverListMetrics.spacing) {
            TextField(String(localized: "Search branches", table: "UIGit", comment: "Search field placeholder"), text: $model.filter)
                .textFieldStyle(.roundedBorder)
                .noFocusRing()
                .focused($searchFocused)
                .onKeyPress(keys: [.upArrow, .downArrow, .leftArrow, .rightArrow]) { arrow($0) }
                .onSubmit(submit)
            HStack(spacing: 4) {
                actionButton(
                    String(localized: "Update", table: "UIGit", comment: "Branches popover action"), "arrow.down.to.line",
                    help: String(localized: "Update (⌘T)", table: "UIGit", comment: "Branches popover action tooltip")) { perform(.update) }
                actionButton(
                    String(localized: "Push", table: "UIGit", comment: "Branches popover action"), "arrow.up.to.line",
                    help: String(localized: "Push (⇧⌘K)", table: "UIGit", comment: "Branches popover action tooltip")) { perform(.push) }
                actionButton(
                    String(localized: "Fetch", table: "UIGit", comment: "Branches popover action"), "arrow.triangle.2.circlepath",
                    help: String(localized: "Fetch", table: "UIGit", comment: "Branches popover action")) { perform(.fetch) }
                BranchActivityView(branches: model)
                    .font(.system(size: 11))
                    .foregroundStyle(Color.theme(.textSecondary))
                Spacer(minLength: 4)
                actionButton(
                    String(localized: "New Branch…", table: "UIGit", comment: "Branches popover action"), "plus",
                    help: String(localized: "New Branch…", table: "UIGit", comment: "Branches popover action")) {
                    mode = .newBranch(startPoint: nil)
                }
            }
            .disabled(model.isBusy)
            Divider()
            PopoverScrollList(selectedID: selection?.selectedID, hoveredID: hoveredID) {
                if sections.isEmpty {
                    Text(
                        model.filter.isEmpty
                            ? String(localized: "No branches", table: "UIGit", comment: "Branches popover empty state")
                            : String(localized: "No matching branches", table: "UIGit", comment: "Branches popover empty search result"))
                        .foregroundStyle(Color.theme(.textSecondary))
                        .padding(6)
                }
                ForEach(sections, id: \.title) { section($0) }
            }
        }
        .padding(PopoverListMetrics.padding)
        .onAppear {
            selection = BranchSelection(in: rows)
            searchFocused = true
        }
        .onChange(of: rows) { _, rows in
            selection?.reconcile(with: rows)
        }
        .onChange(of: model.filter) {
            selection?.reconcile(with: model.sections.flatMap(\.rows), preferringBranch: model.isFiltering)
        }
    }

    private var rows: [BranchTreeRow] { model.sections.flatMap(\.rows) }

    /// Enter в поле поиска. Строки читаются заново: поле может держать замыкание, собранное до
    /// раскрытия папки, и в старом списке строки только что раскрытой папки нет.
    private func submit() {
        if let row = selection?.selected(in: rows) { activate(row) }
    }

    private func arrow(_ press: KeyPress) -> KeyPress.Result {
        hoveredID = nil
        hoverGate.noteKeyboard(pointer: NSEvent.mouseLocation)
        switch BranchSearchArrow.handle(
            press.key, modifiers: press.modifiers, searchIsEmpty: model.filter.isEmpty, rows: rows,
            selection: &selection)
        {
        case .ignored: return .ignored
        case .handled(let change):
            if let change { model.setFolder(change.id, expanded: change.expanded) }
            return .handled
        }
    }

    /// Enter или щелчок: ветка открывает меню действий, папка переключает раскрытие.
    private func activate(_ row: BranchTreeRow) {
        if let entry = row.entry {
            showMenu(for: entry)
        } else if !model.isFiltering {
            model.setFolder(row.id, expanded: !row.isExpanded)
        }
    }

    @ViewBuilder
    private func section(_ section: BranchTreeSection) -> some View {
        PopoverSectionHeader(title: section.title)
        ForEach(section.rows) { row in
            rowView(row)
        }
    }

    private func rowView(_ row: BranchTreeRow) -> some View {
        let isSelected = selection?.selectedID == row.id
        // Курсор и стрелки двигают одну подсветку: наведение выбирает строку.
        return BranchRow(row: row, isSelected: isSelected) { inside in
            guard inside, hoverGate.allowsHover(pointer: NSEvent.mouseLocation) else { return }
            hoveredID = row.id
            selection?.select(id: row.id)
        }
        .background(BranchRowAnchor(id: row.id, anchors: anchors))
        .id(row.id)
        .onTapGesture {
            selection?.select(id: row.id)
            activate(row)
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityValue(row.isFolder ? (row.isExpanded
            ? String(localized: "expanded", table: "UIGit", comment: "Accessibility value of a folder row")
            : String(localized: "collapsed", table: "UIGit", comment: "Accessibility value of a folder row")) : "")
        .accessibilityAction { activate(row) }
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
        popUp(menu, under: entry.id, attempts: 5)
    }

    /// Меню открывается после обработки события: отслеживание меню — вложенный цикл событий.
    /// Строку, которую только что прокрутили в видимую область, список создаёт на следующем
    /// кадре: тогда якоря в окне ещё нет, и попытка повторяется.
    private func popUp(_ menu: NSMenu, under id: String, attempts: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + (attempts < 5 ? 0.03 : 0)) {
            guard let view = anchors.view(for: id), view.window != nil else {
                if attempts > 1 { popUp(menu, under: id, attempts: attempts - 1) }
                return
            }
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: view.isFlipped ? view.bounds.maxY : 0), in: view)
        }
    }

    private func confirmDelete(_ entry: BranchEntry) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(
                entry.isRemote
                    ? String(localized: "Delete remote branch \(entry.name)?", table: "UIGit", comment: "Delete confirmation; argument is the branch name")
                    : String(localized: "Delete branch \(entry.name)?", table: "UIGit", comment: "Delete confirmation; argument is the branch name"))
                .font(.system(size: 13, weight: .semibold))
            if entry.isRemote {
                Text("The branch will be deleted on the remote.", tableName: "UIGit", comment: "Delete confirmation details")
                    .foregroundStyle(Color.theme(.textSecondary))
            }
            HStack {
                Spacer()
                Button(String(localized: "Cancel", table: "UIGit", comment: "Branch form button")) { mode = .list }.keyboardShortcut(.cancelAction)
                Button(String(localized: "Delete", table: "UIGit", comment: "Delete confirmation button")) { perform(.delete(entry)) }.keyboardShortcut(.defaultAction)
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

/// Стрелки в поле поиска попапа веток. Отдельно от вью: проверяется без показа попапа.
enum BranchSearchArrow: Equatable {
    /// Клавиша остаётся полю ввода.
    case ignored
    /// Клавиша обработана; смену раскрытия папки выполняет вызывающий.
    case handled(BranchFolderChange?)

    /// ↑/↓ — по видимым строкам, ←/→ — по дереву и только при пустом поле (иначе двигают каретку);
    /// с ⌥/⇧/⌘/⌃ — поведение поля.
    static func handle(
        _ key: SwiftUI.KeyEquivalent, modifiers: EventModifiers, searchIsEmpty: Bool, rows: [BranchTreeRow],
        selection: inout BranchSelection?
    ) -> BranchSearchArrow {
        guard modifiers.isDisjoint(with: [.option, .shift, .command, .control]) else { return .ignored }
        var next = selection ?? BranchSelection(in: rows)
        var change: BranchFolderChange?
        switch key {
        case .upArrow: next.move(by: -1, in: rows)
        case .downArrow: next.move(by: 1, in: rows)
        case .leftArrow where searchIsEmpty: change = next.arrow(.left, in: rows)
        case .rightArrow where searchIsEmpty: change = next.arrow(.right, in: rows)
        default: return .ignored
        }
        selection = next
        return .handled(change)
    }
}

/// Строка дерева веток: у папки — шеврон раскрытия и значок папки, у ветки — значок
/// `gitCommit` (у текущей — галочка), имя и ahead/behind.
struct BranchRow: View {
    static let folderSymbol = "folder"
    static let branchIcon = BranchButtonLabel.icon
    /// Отступ одного уровня вложенности.
    static let indent: CGFloat = 14

    let row: BranchTreeRow
    /// Выбранная строка (курсор мыши или стрелки) подсвечивается.
    var isSelected = false
    var onHoverChange: (Bool) -> Void = { _ in }

    var body: some View {
        PopoverRow(isSelected: isSelected, indent: CGFloat(row.depth) * Self.indent, onHoverChange: onHoverChange) { content }
            .help(row.entry?.name ?? row.title)
    }

    private var content: some View {
        HStack(spacing: 6) {
            Group {
                if row.isFolder {
                    Image(systemName: row.isExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                } else {
                    Color.clear
                }
            }
            .frame(width: 10, height: 10)
            .foregroundStyle(Color.theme(.textSecondary))
            icon
                .frame(width: 14)
                .foregroundStyle(Color.theme(row.entry?.isCurrent == true ? .accent : .textSecondary))
            Text(row.title)
                .fontWeight(row.entry?.isCurrent == true ? .semibold : .regular)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 8)
            if let entry = row.entry {
                if let sync = entry.syncText {
                    Text(sync).foregroundStyle(Color.theme(.textSecondary))
                }
                if entry.ref.upstreamGone {
                    Text("gone", tableName: "UIGit", comment: "Marker: the upstream branch no longer exists").foregroundStyle(Color.theme(.statusWarning)).help(String(localized: "The upstream branch was deleted", table: "UIGit", comment: "Tooltip of the gone marker"))
                }
            }
        }
    }

    @ViewBuilder
    private var icon: some View {
        if let entry = row.entry {
            if entry.isCurrent {
                Image(systemName: "checkmark")
            } else {
                PanelIconView(icon: Self.branchIcon, size: 11)
            }
        } else {
            Image(systemName: Self.folderSymbol)
        }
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
            TextField(String(localized: "Branch name", table: "UIGit", comment: "Branch name field placeholder"), text: $name)
                .textFieldStyle(.roundedBorder)
                .noFocusRing()
                .onSubmit { if issue == nil { confirm(name, checkout) } }
            if let issue, !name.isEmpty {
                Text(issue).font(.system(size: 11)).foregroundStyle(Color.theme(.statusError))
            }
            if showsCheckout {
                Toggle(String(localized: "Checkout branch", table: "UIGit", comment: "Branch form toggle"), isOn: $checkout)
            }
            HStack {
                Spacer()
                Button(String(localized: "Cancel", table: "UIGit", comment: "Branch form button"), action: cancel).keyboardShortcut(.cancelAction)
                Button(confirmTitle) { confirm(name, checkout) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(issue != nil)
            }
        }
        .padding(12)
    }
}
