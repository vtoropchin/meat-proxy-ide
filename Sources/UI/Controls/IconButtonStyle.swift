import SwiftUI

/// Стиль SwiftUI-кнопки без рамки (значок — `.icon`, текстовая — `.hoverText`): под курсором фон подсвечивается
/// скруглённым прямоугольником, при нажатии — сильнее; недоступная кнопка не подсвечивается.
/// Подсветка рисуется поверх содержимого, поэтому собственный фон метки (выбранная кнопка
/// полосы инструментов) сохраняется. Без анимации. Правило — `docs/panels.md`.
struct IconButtonStyle: ButtonStyle {
    /// Размер кнопки.
    enum Sizing {
        /// Квадрат со стороной в `side` пунктов: область попадания и подсветка.
        case square(CGFloat)
        /// Размер метки плюс отступы (кнопка со своим размером или значок с подписью).
        case fitting(horizontal: CGFloat, vertical: CGFloat)
    }

    var sizing: Sizing = .square(IconButtonMetrics.size)
    var cornerRadius: CGFloat = IconButtonMetrics.cornerRadius

    func makeBody(configuration: Configuration) -> some View {
        IconButtonBody(configuration: configuration, sizing: sizing, cornerRadius: cornerRadius)
    }
}

private struct IconButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let sizing: IconButtonStyle.Sizing
    let cornerRadius: CGFloat
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.forcedHover) private var forcedHover
    @State private var isHovering = false

    private var state: HoverState {
        .resolve(isEnabled: isEnabled, isHovering: isHovering || forcedHover, isPressed: configuration.isPressed)
    }

    var body: some View {
        sized(configuration.label)
            .opacity(state.contentOpacity)
            .contentShape(Rectangle())
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius)
                    .fill(Color.iconButtonFill(state))
                    .allowsHitTesting(false)
            }
            .onHover { isHovering = $0 }
    }

    @ViewBuilder
    private func sized(_ label: ButtonStyleConfiguration.Label) -> some View {
        switch sizing {
        case .square(let side):
            label.frame(width: side, height: side)
        case .fitting(let horizontal, let vertical):
            label.padding(.horizontal, horizontal).padding(.vertical, vertical)
        }
    }
}

extension ButtonStyle where Self == IconButtonStyle {
    /// Квадратная кнопка-значок с подсветкой под курсором.
    static var icon: IconButtonStyle { IconButtonStyle() }

    /// Кнопка с текстом без рамки: та же подсветка, метка с отступами до её края.
    static var hoverText: IconButtonStyle {
        IconButtonStyle(sizing: .fitting(
            horizontal: IconButtonMetrics.textHorizontalPadding, vertical: IconButtonMetrics.textVerticalPadding))
    }

    static func icon(
        _ sizing: IconButtonStyle.Sizing, cornerRadius: CGFloat = IconButtonMetrics.cornerRadius
    ) -> IconButtonStyle {
        IconButtonStyle(sizing: sizing, cornerRadius: cornerRadius)
    }
}
