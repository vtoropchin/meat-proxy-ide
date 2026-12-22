import AppKit
import SwiftUI

/// Ставит однострочный текст по вертикали по центру оптически. Высота строки шрифта
/// несимметрична относительно букв, и текст, отцентрированный по ней, выглядит ниже центра;
/// здесь в центр попадает середина между центрами строчных (x-height) и прописных (cap-height).
struct OpticallyCentered: Layout {
    /// Расстояние от базовой линии вверх до оптического центра букв.
    private let centerAboveBaseline: CGFloat

    init(font: NSFont) {
        centerAboveBaseline = (font.capHeight + font.xHeight) / 4
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        subviews.first?.sizeThatFits(proposal) ?? .zero
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let text = subviews.first else { return }
        let baseline = text.dimensions(in: proposal)[VerticalAlignment.firstTextBaseline]
        let center = baseline - centerAboveBaseline
        text.place(
            at: CGPoint(x: bounds.minX, y: bounds.minY + bounds.height / 2 - center),
            anchor: .topLeading, proposal: proposal)
    }
}
