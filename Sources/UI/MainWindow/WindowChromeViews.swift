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
            PanelIconView(icon: descriptor.icon)
                .frame(width: 28, height: 28)
                .foregroundStyle(Color.theme(showing ? .textPrimary : .textSecondary))
                .background {
                    if showing {
                        RoundedRectangle(cornerRadius: 6).fill(Color.theme(.selectionBackground))
                    }
                }
        }
        .buttonStyle(.icon(.fitting(horizontal: 0, vertical: 0), cornerRadius: 6))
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
    let context: ProjectContext

    var body: some View {
        let active = layout.layout[zone].activePanel.flatMap { registry.descriptor(for: $0) }
        let title = active?.title ?? ""
        HStack(spacing: 6) {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Color.theme(.textPrimary))
                .lineLimit(1)
            Spacer()
            ForEach(active?.headerActions ?? []) { action in
                Button {
                    action.perform(context)
                } label: {
                    Image(systemName: action.symbol)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Color.theme(.textSecondary))
                }
                .buttonStyle(.icon)
                .help(ButtonTooltip.text(action.title, command: action.command))
                .accessibilityLabel(action.title)
            }
            Button {
                layout.toggleZone(zone)
            } label: {
                Image(systemName: "minus")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Color.theme(.textSecondary))
            }
            .buttonStyle(.icon)
            .help(String(localized: "Hide", table: "UIWorkspace", comment: "Tool window hide button"))
            .accessibilityLabel(String(localized: "Hide \(title)", table: "UIWorkspace", comment: "Accessibility label; %@ is a tool window title"))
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
            self.branch = String(localized: "HEAD (detached)", table: "UIWorkspace", comment: "Status bar, detached HEAD")
        }
        if branch.upstream != nil, let ahead = branch.ahead, let behind = branch.behind {
            self.sync = "↑\(ahead) ↓\(behind)"
        } else {
            self.sync = nil
        }
    }
}

/// Статус-бар окна: справа — идущая операция с ветками, ahead/behind относительно upstream и
/// текущая ветка (по клику — попап веток); слева — ошибка обновления репозитория.
struct StatusBarView: View {
    /// `nil` — папка без git: ветки, расхождения и ошибок обновления нет.
    let repository: Repository?
    let branches: BranchesModel?
    var symbols: SymbolIndex?
    var navigation: SymbolNavigation?

    var body: some View {
        let text = BranchStatusText(status: repository?.status)
        HStack(spacing: 6) {
            if let error = repository?.refreshError {
                Image(systemName: "exclamationmark.triangle")
                    .foregroundStyle(Color.theme(.statusWarning))
                    .help(error.message.isEmpty ? String(describing: error) : error.message)
            }
            if let symbols { SymbolIndexStatusView(index: symbols, navigation: navigation) }
            Spacer()
            if let repository, let branches {
                BranchActivityView(branches: branches)
                if let sync = text.sync {
                    Text(sync).help(repository.status?.branch.upstream.map { String(localized: "Compared with \($0)", table: "UIWorkspace", comment: "Status bar tooltip; %@ is the upstream branch") } ?? "")
                }
                BranchStatusButton(branches: branches, text: text)
            }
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
