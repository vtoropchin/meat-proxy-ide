import AppKit
import Core
import SwiftUI
import Testing
@testable import UI

/// Поля ввода не рисуют системную рамку фокуса (`docs/panels.md`).
@MainActor
@Suite struct NoFocusRingTests {
    @Test func helperDisablesFocusRing() {
        let field = NSTextField(string: "x")
        #expect(field.focusRingType != .none)
        #expect(field.disableFocusRing() === field)
        #expect(field.focusRingType == .none)
    }

    @Test func recursiveHelperCoversSubtree() {
        let root = NSView()
        let inner = NSView()
        let field = NSSearchField()
        let text = NSTextView()
        inner.addSubview(field)
        inner.addSubview(text)
        root.addSubview(inner)
        #expect(root.inputViewsWithFocusRing().count == 2)
        root.disableFocusRings()
        #expect(root.inputViewsWithFocusRing().isEmpty)
    }

    @Test func labelsAreNotInputViews() {
        let root = NSView()
        root.addSubview(NSTextField(labelWithString: "label"))
        #expect(root.inputViewsWithFocusRing().isEmpty)
    }

    @Test func findQueryFieldHasNoFocusRing() {
        let host = NSHostingView(rootView: FindQueryField(text: .constant(""), onSubmit: {}))
        let window = hostWindow(host)
        defer { window.close() }
        let field = FindQueryField.find(in: host)
        #expect(field != nil)
        #expect(field.map { $0.focusRingType == NSFocusRingType.none } == true)
    }

    @Test func swiftUIFieldsHaveNoFocusRing() {
        struct Probe: View {
            @State var text = ""
            var body: some View {
                VStack {
                    TextField("a", text: $text).noFocusRing()
                    SecureField("b", text: $text).noFocusRing()
                }
            }
        }
        let host = NSHostingView(rootView: Probe())
        let window = hostWindow(host)
        defer { window.close() }
        #expect(host.inputViewsWithFocusRing().isEmpty)
    }

    @Test func goToLineDialogFieldHasNoFocusRing() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: [.titled], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        EditorDialogs.askGoToLine(current: "1", in: window) { _ in }
        defer { window.close() }
        let alertWindow = window.attachedSheet
        let fields = alertWindow?.contentView?.allSubviews().compactMap { $0 as? NSTextField }.filter(\.isEditable) ?? []
        #expect(!fields.isEmpty)
        #expect(fields.allSatisfy { $0.focusRingType == .none })
        if let sheet = alertWindow { window.endSheet(sheet) }
    }

    /// Охрана от забытых полей: в каждом файле `Sources/UI` вызовов `.noFocusRing()` не меньше,
    /// чем SwiftUI-полей ввода (`TextField(`, `SecureField(`, `TextEditor(`).
    @Test func everySwiftUIFieldInSourcesHasNoFocusRing() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/UI")
        let files = try #require(FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil))
        let pattern = try NSRegularExpression(pattern: #"(?<![A-Za-z])(TextField|SecureField|TextEditor)\("#)
        var checked = 0
        for case let url as URL in files where url.pathExtension == "swift" {
            let text = try String(contentsOf: url, encoding: .utf8)
            let fields = pattern.numberOfMatches(in: text, range: NSRange(text.startIndex..., in: text))
            let guarded = text.components(separatedBy: ".noFocusRing()").count - 1
            #expect(guarded >= fields, "\(url.lastPathComponent): \(fields) fields, \(guarded) .noFocusRing()")
            checked += 1
        }
        #expect(checked > 10)
    }

    private func hostWindow(_ view: NSView) -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 600, height: 300), styleMask: [.titled], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        view.layoutSubtreeIfNeeded()
        return window
    }
}

extension NSView {
    fileprivate func allSubviews() -> [NSView] { subviews + subviews.flatMap { $0.allSubviews() } }
}
