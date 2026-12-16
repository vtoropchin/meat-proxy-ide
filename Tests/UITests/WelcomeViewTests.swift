import AppKit
import Core
import SwiftUI
import Testing
@testable import UI

/// Иконка приложения в шапке Welcome-окна: левый верхний угол, левее имени и версии.
@MainActor
struct WelcomeViewTests {
    @Test func appIconIsDrawnInTopLeftCorner() throws {
        let icon = NSImage(size: NSSize(width: 64, height: 64), flipped: false) { rect in
            NSColor(srgbRed: 1, green: 0, blue: 1, alpha: 1).setFill()
            rect.fill()
            return true
        }
        let size = NSSize(width: 640, height: 400)
        let view = NSHostingView(rootView: WelcomeView(
            model: WelcomeModel(), product: ProductInfo(name: "MeatProxyIDE", version: "1.0"), icon: icon
        ))
        view.frame = NSRect(origin: .zero, size: size)
        view.layoutSubtreeIfNeeded()
        let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)

        let scale = CGFloat(bitmap.pixelsWide) / size.width
        var bounds = CGRect.null
        for y in 0..<bitmap.pixelsHigh {
            for x in 0..<bitmap.pixelsWide {
                guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB),
                      color.redComponent > 0.8, color.greenComponent < 0.3, color.blueComponent > 0.8 else { continue }
                bounds = bounds.union(CGRect(x: CGFloat(x) / scale, y: CGFloat(y) / scale,
                                             width: 1 / scale, height: 1 / scale))
            }
        }

        try #require(!bounds.isNull)
        #expect(abs(bounds.width - 48) < 3)
        #expect(abs(bounds.height - 48) < 3)
        #expect(abs(bounds.minX - 20) < 3)
        // Правее иконки остаётся место для имени и версии внутри боковой колонки.
        #expect(bounds.maxX < 100)
        #expect(bounds.minY < 80)
    }
}
