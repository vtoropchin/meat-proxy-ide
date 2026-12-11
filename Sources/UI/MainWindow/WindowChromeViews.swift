import Core
import SwiftUI

/// Кнопка панели на полосе инструментов (как в JetBrains New UI): подсвечена, когда панель открыта.
struct PanelStripeButton: View {
    let descriptor: PanelDescriptor
    let layout: ProjectLayout

    var body: some View {
        let showing = layout.isShowing(descriptor.id)
        Button {
            layout.togglePanel(descriptor.id)
        } label: {
            Image(systemName: descriptor.symbol)
                .font(.system(size: 14))
                .frame(width: 28, height: 28)
                .foregroundStyle(Color.theme(showing ? .textPrimary : .textSecondary))
                .background {
                    if showing {
                        RoundedRectangle(cornerRadius: 6).fill(Color.theme(.selectionBackground))
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(ButtonTooltip.toolWindow(descriptor))
        .accessibilityLabel(descriptor.title)
        .accessibilityAddTraits(showing ? .isSelected : [])
    }
}

/// Вертикальная полоса инструментов у края окна: панели одной зоны сверху, другой — снизу.
struct ToolStripeView: View {
    let top: [PanelDescriptor]
    let bottom: [PanelDescriptor]
    let layout: ProjectLayout
    let edge: HorizontalEdge

    var body: some View {
        VStack(spacing: 4) {
            ForEach(top) { PanelStripeButton(descriptor: $0, layout: layout) }
            Spacer(minLength: 8)
            ForEach(bottom) { PanelStripeButton(descriptor: $0, layout: layout) }
        }
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.theme(.windowBackground))
        .overlay(alignment: edge == .leading ? .trailing : .leading) {
            Rectangle().fill(Color.theme(.separator)).frame(width: 1)
        }
    }
}

/// Шапка зоны: название открытой панели и кнопка «спрятать зону».
struct ZoneHeaderView: View {
    let zone: PanelZone
    let registry: PanelRegistry
    let layout: ProjectLayout

    var body: some View {
        let title = layout.layout[zone].activePanel.flatMap { registry.descriptor(for: $0)?.title } ?? ""
        HStack(spacing: 6) {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Color.theme(.textPrimary))
                .lineLimit(1)
            Spacer()
            Button {
                layout.toggleZone(zone)
            } label: {
                Image(systemName: "minus")
                    .font(.system(size: 11, weight: .medium))
                    .frame(width: 20, height: 20)
                    .foregroundStyle(Color.theme(.textSecondary))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Hide")
            .accessibilityLabel("Hide \(title)")
        }
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.theme(.panelBackground))
        .overlay(alignment: .bottom) {
            Rectangle().fill(Color.theme(.separator)).frame(height: 1)
        }
    }
}

/// Текст статус-бара о ветке: имя (или detached HEAD) и расхождение с upstream.
/// Отделено от вью, чтобы проверяться тестами.
struct BranchStatusText: Equatable {
    let branch: String
    /// «↑2 ↓1»; `nil` — upstream не задан.
    let sync: String?

    init(branch: String, sync: String?) {
        self.branch = branch
        self.sync = sync
    }

    init(status: WorkingTreeStatus?) {
        guard let branch = status?.branch else {
            self.branch = "—"
            self.sync = nil
            return
        }
        if let name = branch.name {
            self.branch = name
        } else if let head = branch.head {
            self.branch = "HEAD @ \(head.short())"
        } else {
            self.branch = "HEAD (detached)"
        }
        if branch.upstream != nil, let ahead = branch.ahead, let behind = branch.behind {
            self.sync = "↑\(ahead) ↓\(behind)"
        } else {
            self.sync = nil
        }
    }
}

/// Статус-бар окна: текущая ветка (по клику — попап веток), ahead/behind относительно
/// upstream, идущая операция с ветками и её результат.
struct StatusBarView: View {
    let repository: Repository
    let branches: BranchesModel

    var body: some View {
        let text = BranchStatusText(status: repository.status)
        HStack(spacing: 6) {
            BranchStatusButton(branches: branches, text: text)
            if let sync = text.sync {
                Text(sync).help(repository.status?.branch.upstream.map { "Compared with \($0)" } ?? "")
            }
            BranchActivityView(branches: branches)
            if let error = repository.refreshError {
                Image(systemName: "exclamationmark.triangle")
                    .foregroundStyle(Color.theme(.statusWarning))
                    .help(error.message.isEmpty ? String(describing: error) : error.message)
            }
            Spacer()
        }
        .font(.system(size: 12))
        .foregroundStyle(Color.theme(.textSecondary))
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.theme(.windowBackground))
        .overlay(alignment: .top) {
            Rectangle().fill(Color.theme(.separator)).frame(height: 1)
        }
    }
}
