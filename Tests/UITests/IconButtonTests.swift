import AppKit
import Testing
@testable import UI

/// Подсветка кнопок-значков под курсором: правило состояний и поведение `HoverIconButton`.
/// Правило — `docs/panels.md`. Окно и мышь не нужны: события создаются вручную.
@MainActor
@Suite struct IconButtonTests {
    // MARK: Состояние → заливка (чистая логика)

    @Test func idleAndDisabledHaveNoFill() {
        #expect(IconButtonState.idle.fillOpacity == 0)
        #expect(IconButtonState.disabled.fillOpacity == 0)
    }

    @Test func hoverFillIsVisibleAndPressedIsStronger() {
        #expect(IconButtonState.hover.fillOpacity > 0)
        #expect((0.08...0.10).contains(IconButtonState.hover.fillOpacity))
        #expect(IconButtonState.pressed.fillOpacity > IconButtonState.hover.fillOpacity)
        #expect((0.16...0.20).contains(IconButtonState.pressed.fillOpacity))
    }

    @Test func resolveFollowsPointerAndPress() {
        #expect(IconButtonState.resolve(isEnabled: true, isHovering: false, isPressed: false) == .idle)
        #expect(IconButtonState.resolve(isEnabled: true, isHovering: true, isPressed: false) == .hover)
        #expect(IconButtonState.resolve(isEnabled: true, isHovering: true, isPressed: true) == .pressed)
        #expect(IconButtonState.resolve(isEnabled: true, isHovering: false, isPressed: true) == .pressed)
    }

    @Test(arguments: [false, true], [false, true])
    func disabledNeverHighlights(isHovering: Bool, isPressed: Bool) {
        let state = IconButtonState.resolve(isEnabled: false, isHovering: isHovering, isPressed: isPressed)
        #expect(state == .disabled)
        #expect(state.fillOpacity == 0)
    }

    @Test func onlyDisabledDimsContent() {
        #expect(IconButtonState.disabled.contentOpacity == IconButtonMetrics.disabledContentOpacity)
        #expect(IconButtonState.disabled.contentOpacity < 1)
        for state in IconButtonState.allCases where state != .disabled {
            #expect(state.contentOpacity == 1, "\(state)")
        }
        let state = IconButtonState.resolve(isEnabled: false, isHovering: true, isPressed: true)
        #expect(state.contentOpacity < 1)
    }

    @Test func fillColorFollowsOpacity() {
        for state in IconButtonState.allCases {
            let color = NSColor.iconButtonFill(state).usingColorSpace(.sRGB)
            #expect(abs((color?.alphaComponent ?? -1) - state.fillOpacity) < 0.001, "\(state)")
        }
    }

    // MARK: HoverIconButton

    private func enter(_ button: HoverIconButton) {
        button.mouseEntered(with: crossing(.mouseEntered))
    }

    private func exit(_ button: HoverIconButton) {
        button.mouseExited(with: crossing(.mouseExited))
    }

    private func crossing(_ type: NSEvent.EventType) -> NSEvent {
        NSEvent.enterExitEvent(
            with: type, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
            eventNumber: 0, trackingNumber: 0, userData: nil)!
    }

    @Test func buttonHighlightsOnlyWhileEnabledAndPointerInside() {
        let button = HoverIconButton(symbol: "plus", title: "Add")
        #expect(button.visualState == .idle)
        enter(button)
        #expect(button.visualState == .hover)
        button.isEnabled = false
        #expect(button.visualState == .disabled)
        #expect(!button.isHovering)
        // Без окна курсор «нигде»: после включения подсветки нет, пока мышь не войдёт снова.
        button.isEnabled = true
        #expect(button.visualState == .idle)
        enter(button)
        exit(button)
        #expect(button.visualState == .idle)
    }

    @Test func enteringDisabledButtonStaysClear() {
        let button = HoverIconButton(symbol: "plus", title: "Add")
        button.isEnabled = false
        enter(button)
        #expect(button.visualState == .disabled)
        #expect(button.visualState.fillOpacity == 0)
    }

    @Test func windowChangeResetsHover() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 100, height: 100), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let button = HoverIconButton(symbol: "plus", title: "Add")
        window.contentView?.addSubview(button)
        enter(button)
        #expect(button.visualState == .hover)
        button.removeFromSuperview()
        #expect(button.visualState == .idle)
    }

    @Test func trackingAreaCoversVisibleRectInActiveApp() throws {
        let button = HoverIconButton(symbol: "plus", title: "Add")
        // У `NSButton` есть и собственные области (ячейка); нужна ровно одна наша — с владельцем-кнопкой.
        func areas() -> [NSTrackingArea] {
            button.trackingAreas.filter { $0.owner === button && $0.options.contains(.inVisibleRect) }
        }
        button.updateTrackingAreas()
        let area = try #require(areas().first)
        #expect(areas().count == 1)
        #expect(area.options.contains(.mouseEnteredAndExited))
        #expect(area.options.contains(.activeInActiveApp))
        // Повторное обновление не копит области.
        button.updateTrackingAreas()
        #expect(areas().count == 1)
    }

    @Test func buttonIsImageOnlySquareWithLabelAndTooltip() {
        let button = HoverIconButton(symbol: "plus", title: "Add", toolTip: "Add Item (⌘N)")
        #expect(button.imagePosition == .imageOnly)
        #expect(!button.isBordered)
        #expect(button.toolTip == "Add Item (⌘N)")
        #expect(button.accessibilityLabel() == "Add")
        #expect(button.intrinsicContentSize == NSSize(width: IconButtonMetrics.size, height: IconButtonMetrics.size))
    }

    // MARK: Аудит

    @Test func auditFlagsPlainIconButtonsOnly() {
        let root = NSView()
        let plain = NSButton(image: NSImage(systemSymbolName: "plus", accessibilityDescription: "Add") ?? NSImage(), target: nil, action: nil)
        plain.imagePosition = .imageOnly
        let hover = HoverIconButton(symbol: "minus", title: "Remove")
        let checkbox = NSButton(checkboxWithTitle: "", target: nil, action: nil)
        let titled = NSButton(title: "Commit", target: nil, action: nil)
        [plain, hover, checkbox, titled].forEach(root.addSubview)

        #expect(ButtonTooltipAudit.iconButtons(in: root).count == 2)
        #expect(ButtonTooltipAudit.hoverViolations(in: root) == ["not a HoverIconButton: Add"])
        plain.removeFromSuperview()
        #expect(ButtonTooltipAudit.hoverViolations(in: root).isEmpty)
    }
}
