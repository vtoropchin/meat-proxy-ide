import CoreGraphics

/// Состояние кликабельного элемента для подсветки фона: единое правило hover, нажатия,
/// недоступности и выделения. Чистая логика без вью и окна: общая для `IconButtonStyle`
/// (кнопки), `SidebarRowButtonStyle` (кнопки-строки сайдбара), `HoverRow` / `hoverListRow` (строки)
/// и `HoverIconButton` (AppKit), проверяется тестами.
enum HoverState: Equatable, CaseIterable {
    case idle
    case hover
    case pressed
    case disabled
    case selected

    /// Выделение важнее всего, в том числе недоступности (выбранная строка не теряет фон);
    /// недоступный невыбранный элемент не подсвечивается. Кнопки `isSelected` не передают.
    static func resolve(isEnabled: Bool, isHovering: Bool, isPressed: Bool = false, isSelected: Bool = false) -> HoverState {
        if isSelected { return .selected }
        guard isEnabled else { return .disabled }
        if isPressed { return .pressed }
        return isHovering ? .hover : .idle
    }

    /// Непрозрачность заливки кнопки: цвет строит `NSColor.iconButtonFill` из системного цвета текста.
    /// Выбранная кнопка рисует свой фон сама.
    var fillOpacity: CGFloat {
        switch self {
        case .idle, .disabled, .selected: 0
        case .hover: 0.09
        case .pressed: 0.18
        }
    }

    /// Токен фона строки; `idle` и `selected` — фон покоя и фон выделения самой строки.
    func rowToken(idle: ThemeToken?, selected: ThemeToken?) -> ThemeToken? {
        switch self {
        case .idle, .disabled: idle
        case .hover, .pressed: .hoverBackground
        case .selected: selected
        }
    }

    /// Непрозрачность содержимого кнопки: недоступная приглушена, как системная.
    var contentOpacity: CGFloat {
        self == .disabled ? IconButtonMetrics.disabledContentOpacity : 1
    }
}

/// Размеры подсветки кнопок.
enum IconButtonMetrics {
    /// Сторона квадрата кнопки-значка, он же область попадания и подсветка.
    static let size: CGFloat = 22
    static let cornerRadius: CGFloat = 4
    /// Непрозрачность содержимого недоступной кнопки.
    static let disabledContentOpacity: CGFloat = 0.4
    /// Отступы метки текстовой кнопки до края подсветки.
    static let textHorizontalPadding: CGFloat = 6
    static let textVerticalPadding: CGFloat = 4
}
