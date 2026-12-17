import AppKit
import SwiftUI

/// Ставит однострочный текст по вертикали по центру оптически. Высота строки шрифта
/// несимметрична относительно букв, и текст, отцентрированный по ней, выглядит ниже центра;
/// здесь в центр попадает середина между центрами строчных (x-height) и прописных (cap-height).
struct OpticallyCentered: Layout {
    let font: NSFont

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        subviews.first?.sizeThatFits(proposal) ?? .zero
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let text = subviews.first else { return }
        let baseline = text.dimensions(in: proposal)[VerticalAlignment.firstTextBaseline]
        let center = baseline - (font.capHeight + font.xHeight) / 4
        text.place(
            at: CGPoint(x: bounds.minX, y: bounds.minY + bounds.height / 2 - center),
            anchor: .topLeading, proposal: proposal)
    }
}
