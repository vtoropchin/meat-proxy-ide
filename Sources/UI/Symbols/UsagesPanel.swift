import AppKit
import Core
import SwiftUI

extension PanelID {
    /// Панель Usages (снизу): результаты Find Usages.
    public static let usages: PanelID = "usages"
}

extension PanelDescriptor {
    /// Панель Usages: результаты ⌥F7 по файлам. Щелчок только выбирает строку и отдаёт фокус
    /// списку (↑/↓ ходят по строкам), Return или двойной щелчок открывают место. Без индекса
    /// символов остаётся пустой.
    public static var usagesPanel: PanelDescriptor {
        PanelDescriptor(
            id: .usages, title: "Usages", zone: .bottom, order: 350, symbol: "text.magnifyingglass"
        ) { (context: ProjectContext) -> NSView in
            let view = NSHostingView(
                rootView: UsagesPanelView(
                    model: context.symbolNavigation?.usages ?? UsagesModel(),
                    open: { [weak context] in context?.open($0) }))
            // SwiftUI `List` по щелчку первым респондером не становится: стрелки ушли бы редактору.
            view.addGestureRecognizer(FileListFocusRecognizer())
            return view
        }
    }
}

struct UsagesPanelView: View {
    let model: UsagesModel
    let open: @MainActor (SymbolOccurrence) -> Void
    @State private var selection: SymbolOccurrence?
    /// Строка под указателем мыши.
    @State private var hovered: SymbolOccurrence?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(model.title).font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color.theme(.textPrimary))
                if case .searching = model.state { ProgressView().controlSize(.small) }
                Spacer()
            }
            .padding(.horizontal, 10)
            .frame(height: 26)
            Rectangle().fill(Color.theme(.separator)).frame(height: 1)
            content
        }
        .background(Color.theme(.panelBackground))
    }

    @ViewBuilder private var content: some View {
        switch model.state {
        case .idle:
            message("Place the cursor on a symbol and press ⌥F7")
        case .searching:
            message("")
        case .results where model.groups.isEmpty:
            message("No usages found")
        case .results:
            List(selection: $selection) {
                ForEach(model.groups) { group in
                    Section {
                        ForEach(group.rows) { row in
                            UsageRowView(row: row)
                                .tag(row.occurrence)
                                .contentShape(Rectangle())
                                .listRowBackground(
                                    hovered == row.occurrence && selection != row.occurrence
                                        ? Color.theme(.hoverBackground) : nil)
                                .onHover { inside in
                                    if inside {
                                        hovered = row.occurrence
                                    } else if hovered == row.occurrence {
                                        hovered = nil
                                    }
                                }
                        }
                    } header: {
                        Text("\(group.path.rawValue)  \(group.rows.count)")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Color.theme(.textSecondary))
                    }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .environment(\.defaultMinListRowHeight, 18)
            // Return и двойной щелчок; одиночный щелчок только выбирает.
            .contextMenu(forSelectionType: SymbolOccurrence.self, menu: { _ in EmptyView() }) { items in
                if let item = items.first { open(item) }
            }
        }
    }

    private func message(_ text: String) -> some View {
        Text(text).font(.system(size: 12)).foregroundStyle(Color.theme(.textDisabled))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct UsageRowView: View {
    let row: UsagesModel.Row

    var body: some View {
        HStack(spacing: 8) {
            Text("\(row.occurrence.line)")
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(Color.theme(.textSecondary))
                .frame(width: 44, alignment: .trailing)
            Text(SymbolCodeText.attributed(row.line, size: 12)).lineLimit(1)
            Spacer(minLength: 0)
        }
    }
}
