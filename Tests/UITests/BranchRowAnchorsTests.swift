import AppKit
import Testing
@testable import UI

/// Якорь меню ветки находит представление, которое сейчас показывает эту строку в окне:
/// ленивый список переиспользует представления строк и выгружает их из окна.
@MainActor
struct BranchRowAnchorsTests {
    private func attachedView(in window: NSWindow) -> NSView {
        let view = NSView(frame: NSRect(x: 0, y: 0, width: 10, height: 10))
        window.contentView?.addSubview(view)
        return view
    }

    private func window() -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 100, height: 100), styleMask: [.borderless],
            backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        return window
    }

    @Test func reusedViewNoLongerAnchorsItsPreviousRow() {
        let window = window()
        let anchors = BranchRowAnchors()
        let view = attachedView(in: window)
        anchors.register(view, for: "refs/heads/a")
        anchors.register(view, for: "refs/heads/b")
        #expect(anchors.view(for: "refs/heads/a") == nil)
        #expect(anchors.view(for: "refs/heads/b") === view)
    }

    @Test func viewInTheWindowWinsOverADetachedOne() {
        let window = window()
        let anchors = BranchRowAnchors()
        let attached = attachedView(in: window)
        anchors.register(attached, for: "refs/heads/a")
        let detached = NSView()
        anchors.register(detached, for: "refs/heads/a")
        #expect(anchors.view(for: "refs/heads/a") === attached)
    }
}
