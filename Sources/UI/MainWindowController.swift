import AppKit
import Core
import SwiftUI

/// Главное окно приложения. Пока пустое: зоны панелей появятся в своих задачах.
@MainActor
public final class MainWindowController: NSWindowController {
    public init(product: ProductInfo) {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1200, height: 800),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        // Окно живёт столько же, сколько контроллер: ARC, а не AppKit release-on-close.
        window.isReleasedWhenClosed = false
        window.title = product.displayTitle
        window.backgroundColor = .theme(.windowBackground)
        window.contentView = NSHostingView(rootView: EmptyRootView())
        window.center()
        super.init(window: window)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }
}

struct EmptyRootView: View {
    var body: some View {
        Color.theme(.panelBackground).frame(minWidth: 600, minHeight: 400)
    }
}
