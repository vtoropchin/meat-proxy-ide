import Core
import SwiftUI

extension ProjectMenuActions {
    /// Что делает строка попапа проектов: открытый проект — вперёд его окно, недавний — открыть.
    @MainActor
    func activate(_ row: ProjectSwitcher.Row) {
        switch row {
        case .action(.open): chooseAndOpen()
        case .action(.clone): clone()
        case .project(let item, in: .open): focus(item.project)
        case .project(let item, in: .recent): openRecent(item.project)
        }
    }
}

/// Попап проектов кнопки заголовка окна, того же вида, что попап веток: поиск, «Open…» и
/// «Clone Repository…», открытые и недавние проекты. Строки, поиск и выбор — `Core.ProjectSwitcher`.
struct ProjectsPopover: View {
    /// Строка выбрана Enter или щелчком; закрыть попап и выполнить — дело вызывающего.
    let activate: (ProjectSwitcher.Row) -> Void
    let close: () -> Void
    @State private var switcher: ProjectSwitcher
    @FocusState private var searchFocused: Bool

    init(
        sections: [ProjectMenu.Section], activate: @escaping (ProjectSwitcher.Row) -> Void,
        close: @escaping () -> Void = {}
    ) {
        self.activate = activate
        self.close = close
        _switcher = State(initialValue: ProjectSwitcher(sections: sections))
    }

    var body: some View {
        let sections = switcher.sections
        VStack(alignment: .leading, spacing: PopoverListMetrics.spacing) {
            TextField("Search projects", text: $switcher.filter)
                .textFieldStyle(.roundedBorder)
                .noFocusRing()
                .focused($searchFocused)
                .onKeyPress(.upArrow) { move(by: -1) }
                .onKeyPress(.downArrow) { move(by: 1) }
                .onKeyPress(.escape) {
                    close()
                    return .handled
                }
                .onSubmit {
                    if let row = switcher.selected { activate(row) }
                }
            VStack(alignment: .leading, spacing: 0) {
                ForEach(switcher.actionRows) { rowView($0) }
            }
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        if sections.isEmpty {
                            Text(switcher.filter.isEmpty ? "No projects" : "No matching projects")
                                .foregroundStyle(Color.theme(.textSecondary))
                                .padding(PopoverListMetrics.rowHorizontalPadding)
                        }
                        ForEach(sections, id: \.title) { section in
                            PopoverSectionHeader(title: section.title)
                            ForEach(section.items.map { ProjectSwitcher.Row.project($0, in: section.kind) }) {
                                rowView($0)
                            }
                        }
                    }
                }
                .frame(height: PopoverListMetrics.listHeight)
                .onChange(of: switcher.selectedID) { _, id in
                    if let id { proxy.scrollTo(id) }
                }
                .onAppear {
                    if let id = switcher.selectedID { proxy.scrollTo(id) }
                }
            }
        }
        .padding(PopoverListMetrics.padding)
        .popoverListFrame()
        .onAppear { searchFocused = true }
    }

    private func move(by offset: Int) -> KeyPress.Result {
        switcher.move(by: offset)
        return .handled
    }

    private func rowView(_ row: ProjectSwitcher.Row) -> some View {
        let isSelected = switcher.selectedID == row.id
        return ProjectPopoverRow(row: row, isSelected: isSelected) { inside in
            if inside { switcher.select(id: row.id) }
        }
        .id(row.id)
        .onTapGesture {
            switcher.select(id: row.id)
            activate(row)
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityAction { activate(row) }
    }
}

/// Строка попапа проектов: у действия — значок и название, у проекта — аватар, имя и путь
/// второй строкой; текущий проект помечен галочкой, как текущая ветка.
struct ProjectPopoverRow: View {
    static func symbol(for action: ProjectSwitcher.Action) -> String {
        switch action {
        case .open: "folder"
        case .clone: "arrow.down.circle"  // как у кнопки клона в Welcome
        }
    }

    let row: ProjectSwitcher.Row
    var isSelected = false
    var onHoverChange: (Bool) -> Void = { _ in }

    var body: some View {
        PopoverRow(isSelected: isSelected, onHoverChange: onHoverChange) {
            switch row {
            case .action(let action):
                HStack(spacing: 6) {
                    Image(systemName: Self.symbol(for: action))
                        .frame(width: 20)
                        .foregroundStyle(Color.theme(.textSecondary))
                    Text(action.title).lineLimit(1)
                    Spacer(minLength: 8)
                }
            case .project(let item, _):
                HStack(spacing: 6) {
                    Image(nsImage: ProjectAvatarStyle.image(for: item.project, size: 20))
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(item.name)
                            .fontWeight(item.isCurrent ? .semibold : .regular)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Text(item.displayPath)
                            .font(.system(size: PopoverListMetrics.secondaryFontSize))
                            .foregroundStyle(Color.theme(.textSecondary))
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Spacer(minLength: 8)
                    if item.isCurrent {
                        Image(systemName: "checkmark")
                            .foregroundStyle(Color.theme(.accent))
                            .accessibilityLabel("Current project")
                    }
                }
            }
        }
        .help(help)
    }

    private var help: String {
        switch row {
        case .action(let action): action.title
        case .project(let item, _): item.project.path
        }
    }
}
