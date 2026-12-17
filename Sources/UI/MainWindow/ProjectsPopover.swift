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
    @State private var hoveredID: ProjectSwitcher.Row.ID?
    @State private var hoverGate = PopoverHoverGate()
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
            TextField(String(localized: "Search projects", table: "UIWorkspace", comment: "Search field placeholder"), text: $switcher.filter)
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
            PopoverScrollList(selectedID: switcher.selectedID, hoveredID: hoveredID) {
                if sections.isEmpty {
                    Text(switcher.filter.isEmpty ? String(localized: "No projects", table: "UIWorkspace", comment: "Projects popover empty state") : String(localized: "No matching projects", table: "UIWorkspace", comment: "Projects popover empty state"))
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
        .padding(PopoverListMetrics.padding)
        .popoverListFrame()
        .onAppear { searchFocused = true }
    }

    private func move(by offset: Int) -> KeyPress.Result {
        hoveredID = nil
        hoverGate.noteKeyboard(pointer: NSEvent.mouseLocation)
        switcher.move(by: offset)
        return .handled
    }

    private func rowView(_ row: ProjectSwitcher.Row) -> some View {
        let isSelected = switcher.selectedID == row.id
        return ProjectPopoverRow(row: row, isSelected: isSelected) { inside in
            guard inside, hoverGate.allowsHover(pointer: NSEvent.mouseLocation) else { return }
            hoveredID = row.id
            switcher.select(id: row.id)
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
                            .accessibilityLabel(String(localized: "Current project", table: "UIWorkspace", comment: "Accessibility label of the checkmark"))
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
