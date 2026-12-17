import SwiftUI

/// Кнопка-строка сайдбара (действия Welcome): строка на всю ширину колонки, значок в колонке
/// фиксированной ширины, подсветка `hoverBackground` под содержимым — текст не тускнеет.
/// При нажатии фон темнее на тон, недоступная не подсвечивается. Без анимации. Правило — `docs/panels.md`.
struct SidebarRowButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        SidebarRowBody(configuration: configuration)
    }
}

/// Размеры строки сайдбара.
enum SidebarRowMetrics {
    static let height: CGFloat = 28
    static let cornerRadius: CGFloat = 6
    /// Отступ содержимого от края подсветки; колонка сдвигает строки на него влево,
    /// чтобы значки стояли на одной линии с шапкой.
    static let horizontalPadding: CGFloat = 8
    static let iconWidth: CGFloat = 16
    static let iconSpacing: CGFloat = 8
}

private struct SidebarRowBody: View {
    let configuration: ButtonStyleConfiguration
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.forcedHover) private var forcedHover
    @State private var isHovering = false

    private var state: HoverState {
        .resolve(isEnabled: isEnabled, isHovering: isHovering || forcedHover, isPressed: configuration.isPressed)
    }

    var body: some View {
        configuration.label
            .labelStyle(SidebarRowLabelStyle(isActive: state == .hover || state == .pressed))
            .opacity(state.contentOpacity)
            .padding(.horizontal, SidebarRowMetrics.horizontalPadding)
            .frame(maxWidth: .infinity, minHeight: SidebarRowMetrics.height, alignment: .leading)
            .background {
                if let token = state.rowToken(idle: nil, selected: nil) {
                    RoundedRectangle(cornerRadius: SidebarRowMetrics.cornerRadius)
                        .fill(Color.theme(token))
                        .overlay {
                            // Нажатие: тот же фон, темнее на тон.
                            if state == .pressed {
                                RoundedRectangle(cornerRadius: SidebarRowMetrics.cornerRadius)
                                    .fill(Color.iconButtonFill(.hover))
                            }
                        }
                }
            }
            .contentShape(Rectangle())
            .onHover { isHovering = $0 }
    }
}

/// Значок в колонке `iconWidth`, вторичного цвета; под курсором — цвета текста.
private struct SidebarRowLabelStyle: LabelStyle {
    let isActive: Bool

    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: SidebarRowMetrics.iconSpacing) {
            configuration.icon
                .frame(width: SidebarRowMetrics.iconWidth)
                .foregroundStyle(Color.theme(isActive ? .textPrimary : .textSecondary))
            configuration.title
        }
    }
}

extension ButtonStyle where Self == SidebarRowButtonStyle {
    /// Кнопка-строка сайдбара на всю ширину колонки.
    static var sidebarRow: SidebarRowButtonStyle { SidebarRowButtonStyle() }
}
