import Core
import SwiftUI

extension PanelID {
    /// Панель Usages (снизу): результаты Find Usages.
    public static let usages: PanelID = "usages"
}

extension PanelDescriptor {
    /// Панель Usages: результаты ⌥F7 по файлам, щелчок или Return открывает место. Без индекса
    /// символов остаётся пустой.
    public static var usagesPanel: PanelDescriptor {
        PanelDescriptor(
            id: .usages, title: "Usages", zone: .bottom, order: 350, symbol: "text.magnifyingglass"
        ) { (context: ProjectContext) in
            UsagesPanelView(
                model: context.symbolNavigation?.usages ?? UsagesModel(),
                open: { [weak context] in context?.open($0) })
        }
    }
}

struct UsagesPanelView: View {
    let model: UsagesModel
    let open: @MainActor (SymbolOccurrence) -> Void
    @State private var selection: SymbolOccurrence?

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
                                .onTapGesture {
                                    selection = row.occurrence
                                    open(row.occurrence)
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
            .onKeyPress(.return) {
                guard let selection else { return .ignored }
                open(selection)
                return .handled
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
            Text(row.preview).font(.system(size: 12, design: .monospaced)).lineLimit(1)
                .foregroundStyle(Color.theme(.textPrimary))
            Spacer(minLength: 0)
        }
    }
}
