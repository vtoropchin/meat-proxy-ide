import AppKit
import SwiftUI
import Testing
@testable import UI

/// Список попапов веток и проектов не тянется за край: упругость прокрутки снята.
@MainActor
struct PopoverScrollListTests {
    private func scrollViews(in view: NSView) -> [NSScrollView] {
        (view as? NSScrollView).map { [$0] } ?? [] + view.subviews.flatMap(scrollViews(in:))
    }

    @Test func listStopsAtTheEdgeWithoutBounce() throws {
        let list = PopoverScrollList(selectedID: "row-0") {
            ForEach(0..<100, id: \.self) { index in
                Text("Row \(index)").id("row-\(index)")
            }
        }
        let host = NSHostingView(rootView: list.frame(width: 300))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 300, height: 400), styleMask: [.borderless],
            backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.layoutSubtreeIfNeeded()

        let scrollView = try #require(scrollViews(in: host).first, "ScrollView не отрисован")
        #expect(scrollView.verticalScrollElasticity == .none)
        #expect(scrollView.horizontalScrollElasticity == .none)
        window.contentView = nil
    }
}
