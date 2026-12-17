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

/// Прокручиваемый список попапа (ветки, проекты): высота постоянна, упругой прокрутки за край
/// нет. К выбранной строке список прокручивается, когда выбор сдвинули клавишами или фильтром;
/// строку под курсором (`hoveredID`) не прокручивает: иначе прокрутка колесом спорит с
/// наведением, и список дёргается.
struct PopoverScrollList<ID: Hashable, Content: View>: View {
    let selectedID: ID?
    /// Строка, которую выбрало наведение мыши.
    var hoveredID: ID?
    @ViewBuilder let content: () -> Content

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    content()
                }
                .background(RigidScrollEdges())
            }
            .frame(height: PopoverListMetrics.listHeight)
            .onChange(of: selectedID) { _, id in
                if let id, id != hoveredID { proxy.scrollTo(id) }
            }
            .onAppear {
                if let selectedID { proxy.scrollTo(selectedID) }
            }
        }
    }
}

/// Снимает упругость с `NSScrollView`, в котором лежит: прокрутка останавливается на краю.
struct RigidScrollEdges: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { RigidView() }
    func updateNSView(_ nsView: NSView, context: Context) {}

    final class RigidView: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let scrollView = enclosingScrollView else { return }
            scrollView.verticalScrollElasticity = .none
            scrollView.horizontalScrollElasticity = .none
        }
    }
}

/// Наведение выбирает строку попапа, только если мышь сдвинулась после последнего шага
/// клавишами. Иначе прокрутка к выбранной строке проносит строки под неподвижным курсором,
/// и наведение возвращает выбор назад.
struct PopoverHoverGate {
    /// Положение курсора (экранные координаты) при последнем шаге клавишами.
    private var keyboardPointer: CGPoint?

    /// Шаг клавишами: наведение молчит, пока курсор стоит на `pointer`.
    mutating func noteKeyboard(pointer: CGPoint) {
        keyboardPointer = pointer
    }

    /// Может ли наведение при курсоре на `pointer` выбрать строку.
    mutating func allowsHover(pointer: CGPoint) -> Bool {
        guard let keyboardPointer else { return true }
        if pointer == keyboardPointer { return false }
        self.keyboardPointer = nil
        return true
    }
}
