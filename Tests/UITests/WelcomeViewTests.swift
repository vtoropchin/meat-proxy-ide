import AppKit
import Core
import SwiftUI
import Testing
@testable import UI

/// Иконка приложения в шапке Welcome-окна: левый верхний угол, левее имени и версии.
@MainActor
@Suite(.serialized) struct WelcomeViewTests {
    @Test func appIconIsDrawnInTopLeftCorner() throws {
        // Как у `Support/AppIcon.svg`: тело 824 из 1024 с прозрачным полем 100 со всех сторон.
        let icon = NSImage(size: NSSize(width: 1024, height: 1024), flipped: false) { _ in
            NSColor(srgbRed: 1, green: 0, blue: 1, alpha: 1).setFill()
            NSRect(x: 100, y: 100, width: 824, height: 824).fill()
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
        // Видимая плитка: 56 pt × 824/1024 ≈ 45 pt, прозрачное поле обрезано — левый край на краю колонки.
        #expect(abs(bounds.width - 45) < 3)
        #expect(abs(bounds.height - 45) < 3)
        #expect(abs(bounds.minX - 20) < 3)
        // Правее иконки остаётся место для имени и версии внутри боковой колонки.
        #expect(bounds.maxX < 100)
        #expect(bounds.minY < 80)
    }

    // MARK: Кнопки строки недавнего проекта

    /// Щёлкает по кнопке первой строки; `forcedHover` делает кнопки видимыми. Кнопки — квадраты 22 pt
    /// у правого края строки (отступ 12 pt, промежуток 2 pt), строка начинается на 6 pt ниже верха.
    private func click(at point: NSPoint, model: WelcomeModel) async throws {
        let view = NSHostingView(rootView: WelcomeView(
            model: model, product: ProductInfo(name: "MeatProxyIDE", version: "1.0"),
            icon: NSImage(size: NSSize(width: 48, height: 48))
        ).environment(\.forcedHover, true))
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: Self.size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        // Без окна на экране SwiftUI события мыши не обрабатывает; окно стоит за краем экрана.
        window.setFrameOrigin(NSPoint(x: -10_000, y: -10_000))
        window.orderFrontRegardless()
        defer {
            window.orderOut(nil)
            window.contentView = nil
        }
        view.frame = NSRect(origin: .zero, size: Self.size)
        view.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(200))
        view.layoutSubtreeIfNeeded()
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = try #require(NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
                pressure: type == .leftMouseDown ? 1 : 0))
            window.sendEvent(event)
            try await Task.sleep(for: .milliseconds(100))
        }
    }

    private static let size = NSSize(width: 640, height: 400)
    private static let buttonY = size.height - 28
    private static let openButton = NSPoint(x: size.width - 12 - 22 - 2 - 11, y: buttonY)
    private static let removeButton = NSPoint(x: size.width - 12 - 11, y: buttonY)

    @Test func openButtonOpensItsProject() async throws {
        let project = ProjectLocation(path: "/tmp/alpha")
        let model = WelcomeModel()
        model.recent = [project]
        var opened: [ProjectLocation] = []
        var removed: [ProjectLocation] = []
        model.onOpenRecent = { opened.append($0) }
        model.onRemoveRecent = { removed.append($0) }
        try await click(at: Self.openButton, model: model)
        #expect(opened == [project])
        #expect(removed.isEmpty)
    }

    @Test func removeButtonRemovesItsProjectWithoutOpening() async throws {
        let project = ProjectLocation(path: "/tmp/alpha")
        let model = WelcomeModel()
        model.recent = [project]
        var opened: [ProjectLocation] = []
        var removed: [ProjectLocation] = []
        model.onOpenRecent = { opened.append($0) }
        model.onRemoveRecent = { removed.append($0) }
        try await click(at: Self.removeButton, model: model)
        #expect(removed == [project])
        #expect(opened.isEmpty)
    }

    /// Нажатие в офскрин-окне до фокуса SwiftUI не доходит, поэтому проверяется само правило клавиш.
    @Test func deleteAndForwardDeleteWithoutModifiersRemove() {
        for key: SwiftUI.KeyEquivalent in [.delete, "\u{7F}", .deleteForward] {
            #expect(WelcomeView.isRemoveKey(key, modifiers: []))
            #expect(!WelcomeView.isRemoveKey(key, modifiers: .command))
            #expect(!WelcomeView.isRemoveKey(key, modifiers: .option))
        }
        #expect(!WelcomeView.isRemoveKey("a", modifiers: []))
        #expect(!WelcomeView.isRemoveKey(.return, modifiers: []))
    }
}
