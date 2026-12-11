import CoreGraphics

/// Состояние кнопки-значка для подсветки фона. Чистая логика без вью и окна: общая для
/// `IconButtonStyle` (SwiftUI) и `HoverIconButton` (AppKit), проверяется тестами.
enum IconButtonState: Equatable, CaseIterable {
    case idle
    case hover
    case pressed
    case disabled

    /// Недоступная кнопка не подсвечивается ни под курсором, ни при нажатии.
    static func resolve(isEnabled: Bool, isHovering: Bool, isPressed: Bool) -> IconButtonState {
        guard isEnabled else { return .disabled }
        if isPressed { return .pressed }
        return isHovering ? .hover : .idle
    }

    /// Непрозрачность заливки: цвет строит `NSColor.iconButtonFill` из системного цвета текста.
    var fillOpacity: CGFloat {
        switch self {
        case .idle, .disabled: 0
        case .hover: 0.09
        case .pressed: 0.18
        }
    }

    /// Непрозрачность содержимого (значка): недоступная кнопка приглушена, как системная.
    var contentOpacity: CGFloat {
        self == .disabled ? IconButtonMetrics.disabledContentOpacity : 1
    }
}

/// Размеры подсветки кнопки-значка.
enum IconButtonMetrics {
    /// Сторона квадрата кнопки, он же область попадания и подсветка.
    static let size: CGFloat = 22
    static let cornerRadius: CGFloat = 4
    /// Непрозрачность значка недоступной кнопки.
    static let disabledContentOpacity: CGFloat = 0.4
}
