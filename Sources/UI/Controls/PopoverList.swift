import SwiftUI

// Общее оформление попапов-списков кнопок заголовка окна (ветки, проекты): размеры,
// заголовок секции и строка с подсветкой выбора.

enum PopoverListMetrics {
    static let width: CGFloat = 340
    /// Высота списка постоянна: попап не прыгает при фильтре.
    static let listHeight: CGFloat = 360
    static let padding: CGFloat = 10
    static let spacing: CGFloat = 6
    static let rowHorizontalPadding: CGFloat = 6
    static let rowVerticalPadding: CGFloat = 3
    static let rowCornerRadius: CGFloat = 4
    static let fontSize: CGFloat = 12
    static let secondaryFontSize: CGFloat = 11
}

extension View {
    func popoverListFrame() -> some View {
        frame(width: PopoverListMetrics.width)
            .background(Color.theme(.panelBackground))
    }
}

struct PopoverSectionHeader: View {
    let title: String

    var body: some View {
        Text(title)
            .font(.system(size: PopoverListMetrics.secondaryFontSize, weight: .semibold))
            .foregroundStyle(Color.theme(.textSecondary))
            .padding(.horizontal, PopoverListMetrics.rowHorizontalPadding)
            .padding(.top, 6)
            .padding(.bottom, 2)
    }
}

/// Строка попапа-списка. Курсор и стрелки двигают одну подсветку, поэтому своего фона
/// под курсором нет: наведение выбирает строку через `onHoverChange`.
struct PopoverRow<Content: View>: View {
    var isSelected = false
    /// Отступ слева сверх обычного (вложенность в дереве).
    var indent: CGFloat = 0
    var onHoverChange: (Bool) -> Void = { _ in }
    @ViewBuilder let content: () -> Content

    var body: some View {
        HoverRow(
            isSelected: isSelected, cornerRadius: PopoverListMetrics.rowCornerRadius,
            highlightsHover: false, onHoverChange: onHoverChange
        ) { _ in
            content()
                .font(.system(size: PopoverListMetrics.fontSize))
                .foregroundStyle(Color.theme(.textPrimary))
                .padding(.leading, PopoverListMetrics.rowHorizontalPadding + indent)
                .padding(.trailing, PopoverListMetrics.rowHorizontalPadding)
                .padding(.vertical, PopoverListMetrics.rowVerticalPadding)
        }
    }
}
