import SwiftUI

// Подсветка кликабельных строк под курсором: правило цвета — `HoverState.rowToken`,
// выделение важнее курсора, анимации нет. SwiftUI-`onHover` живёт только в `UI/Controls`:
// здесь (строки), в `IconButtonStyle` (кнопки) и `SidebarRowButtonStyle` (кнопки-строки сайдбара).
// Правило — `docs/panels.md`.

extension EnvironmentValues {
    /// Шов для тестов: считать курсор находящимся над элементом (офскрин мыши нет).
    @Entry var forcedHover = false
}

/// Строка или вкладка со своим фоном (`LazyVStack`, полоса вкладок). Содержимое получает
/// признак «курсор над строкой» — например, чтобы показать кнопку закрытия.
struct HoverRow<Content: View>: View {
    var isSelected = false
    /// Фон покоя; `nil` — прозрачный.
    var idle: ThemeToken? = nil
    var selected: ThemeToken = .selectionBackground
    var cornerRadius: CGFloat = 0
    /// `false` — у строки нет своего фона под курсором: наведение само двигает выделение.
    var highlightsHover = true
    /// Побочный эффект наведения (попап веток: курсор двигает выбор).
    var onHoverChange: (Bool) -> Void = { _ in }
    @ViewBuilder let content: (_ isHovered: Bool) -> Content

    @State private var isHovering = false
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.forcedHover) private var forcedHover

    var body: some View {
        let hovering = isHovering || forcedHover
        let state = HoverState.resolve(
            isEnabled: isEnabled, isHovering: hovering && highlightsHover, isSelected: isSelected)
        content(hovering)
            .background {
                if let token = state.rowToken(idle: idle, selected: selected) {
                    RoundedRectangle(cornerRadius: cornerRadius).fill(Color.theme(token))
                }
            }
            .contentShape(Rectangle())
            .onHover {
                isHovering = $0
                onHoverChange($0)
            }
    }
}

/// Подсветка строки SwiftUI `List`: фон строки под курсором. Выделение рисует сам список,
/// поэтому у выбранной строки фон не задаётся.
private struct HoverListRow: ViewModifier {
    let isSelected: Bool
    @State private var isHovering = false
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.forcedHover) private var forcedHover

    func body(content: Content) -> some View {
        let state = HoverState.resolve(
            isEnabled: isEnabled, isHovering: isHovering || forcedHover, isSelected: isSelected)
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .listRowBackground(state.rowToken(idle: nil, selected: nil).map { Color.theme($0) })
            .onHover { isHovering = $0 }
    }
}

extension View {
    /// Строка `List` с подсветкой под курсором; вешается на содержимое строки.
    func hoverListRow(isSelected: Bool) -> some View {
        modifier(HoverListRow(isSelected: isSelected))
    }
}
