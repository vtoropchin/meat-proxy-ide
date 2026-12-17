import AppKit
import Core
import SwiftUI
import Testing
@testable import UI

/// Единый механизм подсветки под курсором: правило `HoverState` для строк и кнопок
/// и его применение на Welcome. Правило — `docs/panels.md`.
@MainActor
@Suite struct HoverHighlightTests {
    // MARK: Правило

    @Test func selectionBeatsHoverAndPress() {
        #expect(HoverState.resolve(isEnabled: true, isHovering: true, isSelected: true) == .selected)
        #expect(HoverState.resolve(isEnabled: true, isHovering: true, isPressed: true, isSelected: true) == .selected)
        #expect(HoverState.resolve(isEnabled: true, isHovering: false, isSelected: true) == .selected)
    }

    @Test func selectionSurvivesDisabledButHoverDoesNot() {
        #expect(HoverState.resolve(isEnabled: false, isHovering: true, isSelected: true) == .selected)
        #expect(HoverState.resolve(isEnabled: false, isHovering: false, isSelected: true) == .selected)
        #expect(HoverState.resolve(isEnabled: false, isHovering: true, isSelected: false) == .disabled)
    }

    @Test func rowTokens() {
        let idle = ThemeToken.panelBackground
        let selected = ThemeToken.selectionBackground
        #expect(HoverState.idle.rowToken(idle: idle, selected: selected) == idle)
        #expect(HoverState.disabled.rowToken(idle: idle, selected: selected) == idle)
        #expect(HoverState.hover.rowToken(idle: idle, selected: selected) == .hoverBackground)
        #expect(HoverState.selected.rowToken(idle: idle, selected: selected) == selected)
        #expect(HoverState.idle.rowToken(idle: nil, selected: nil) == nil)
        // Строка `List`: выделение рисует список, свой фон не задаётся.
        #expect(HoverState.selected.rowToken(idle: nil, selected: nil) == nil)
    }

    @Test func selectedButtonHasNoFillOfItsOwn() {
        #expect(HoverState.selected.fillOpacity == 0)
    }

    @Test func textButtonStyleUsesLabelPadding() {
        guard case .fitting(let horizontal, let vertical) = IconButtonStyle.hoverText.sizing else {
            Issue.record("expected fitting sizing")
            return
        }
        #expect(horizontal == IconButtonMetrics.textHorizontalPadding)
        #expect(vertical == IconButtonMetrics.textVerticalPadding)
    }

    // MARK: Единственность механизма

    @Test func onHoverLivesOnlyInControls() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/UI")
        let files = try #require(FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil))
        var scanned = 0
        var offenders: [String] = []
        for case let url as URL in files where url.pathExtension == "swift" {
            scanned += 1
            guard url.deletingLastPathComponent().lastPathComponent != "Controls" else { continue }
            let source = try String(contentsOf: url, encoding: .utf8)
            if source.contains(".onHover") || source.contains(".onContinuousHover") {
                offenders.append(url.lastPathComponent)
            }
        }
        #expect(scanned > 50)
        #expect(offenders.isEmpty, "SwiftUI hover — только через UI/Controls: \(offenders)")
    }

    // MARK: Строки

    private func pixels(of row: some View, hovered: Bool) throws -> Data {
        let view = NSHostingView(rootView: row
            .frame(width: 200, height: 30, alignment: .leading)
            .environment(\.forcedHover, hovered))
        view.appearance = NSAppearance(named: .aqua)
        view.frame = NSRect(x: 0, y: 0, width: 200, height: 30)
        view.layoutSubtreeIfNeeded()
        let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        return try #require(bitmap.tiffRepresentation)
    }

    @Test func rowHighlightsUnderPointerByDefault() throws {
        let row = HoverRow { _ in Color.clear.frame(width: 200, height: 30) }
        #expect(try pixels(of: row, hovered: false) != pixels(of: row, hovered: true))
    }

    /// В попапе веток наведение выбирает строку: отдельного фона под курсором нет, иначе после ↓
    /// видны две подсветки.
    @Test func branchRowHasNoHighlightOfItsOwnUnderPointer() throws {
        let refs = [Ref(fullName: "refs/heads/topic", kind: .localBranch, target: ObjectID("a"))]
        let treeRow = try #require(BranchTreeSection.sections(refs: refs, filter: "", expansion: [:]).first?.rows.first)
        let row = BranchRow(row: treeRow, isSelected: false)
        #expect(try pixels(of: row, hovered: false) == pixels(of: row, hovered: true))
        #expect(try pixels(of: row, hovered: false) != pixels(of: BranchRow(row: treeRow, isSelected: true), hovered: false))
    }

    @Test func selectedRowKeepsItsFillWhenDisabled() throws {
        let selected = HoverRow(isSelected: true) { _ in Color.clear.frame(width: 200, height: 30) }
        let plain = HoverRow { _ in Color.clear.frame(width: 200, height: 30) }
        #expect(try pixels(of: selected.disabled(true), hovered: true) != pixels(of: plain.disabled(true), hovered: true))
    }

    @Test func rowSelectedWithHoverFillLooksLikeHoveredRow() throws {
        let selected = HoverRow(isSelected: true, selected: .hoverBackground) { _ in Color.clear.frame(width: 200, height: 30) }
        let plain = HoverRow { _ in Color.clear.frame(width: 200, height: 30) }
        #expect(try pixels(of: selected, hovered: false) == pixels(of: plain, hovered: true))
        #expect(try pixels(of: selected, hovered: true) == pixels(of: plain, hovered: true))
    }

    // MARK: Welcome

    private static let size = NSSize(width: 640, height: 400)
    private static let sidebarWidth: CGFloat = 250

    /// Офскрин-снимок Welcome; `hovered` подставляет курсор над всеми элементами.
    private func render(hovered: Bool, recent: [ProjectLocation] = [], isCloning: Bool = false) async throws -> NSBitmapImageRep {
        let model = WelcomeModel()
        model.recent = recent
        model.isCloning = isCloning
        let view = NSHostingView(rootView: WelcomeView(
            model: model, product: ProductInfo(name: "MeatProxyIDE", version: "1.0"), icon: NSImage(size: NSSize(width: 48, height: 48))
        ).environment(\.forcedHover, hovered))
        view.appearance = NSAppearance(named: .aqua)
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: Self.size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        view.frame = NSRect(origin: .zero, size: Self.size)
        view.layoutSubtreeIfNeeded()
        // `List` строит строки на следующем проходе главного цикла.
        try await Task.sleep(for: .milliseconds(200))
        view.layoutSubtreeIfNeeded()
        let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        window.contentView = nil
        return bitmap
    }

    /// Область различающихся пикселей двух снимков в пунктах (начало координат сверху слева).
    private func difference(_ a: NSBitmapImageRep, _ b: NSBitmapImageRep, in x: Range<CGFloat>) -> CGRect {
        let scale = CGFloat(a.pixelsWide) / Self.size.width
        var bounds = CGRect.null
        for py in 0..<a.pixelsHigh {
            for px in Int(x.lowerBound * scale)..<Int(x.upperBound * scale) where a.colorAt(x: px, y: py) != b.colorAt(x: px, y: py) {
                bounds = bounds.union(CGRect(x: CGFloat(px) / scale, y: CGFloat(py) / scale, width: 1 / scale, height: 1 / scale))
            }
        }
        return bounds
    }

    @Test func sidebarButtonsHighlightUnderPointer() async throws {
        let idle = try await render(hovered: false)
        let hovered = try await render(hovered: true)
        let changed = difference(idle, hovered, in: 0..<Self.sidebarWidth)
        try #require(!changed.isNull)
        // Обе кнопки: от «Open…» до «Clone Repository…».
        #expect(changed.height > 35)
    }

    /// Подсветка действий — строка на всю ширину колонки, а не плашка по длине подписи.
    @Test func sidebarButtonHighlightSpansColumnWidth() async throws {
        let changed = difference(try await render(hovered: false), try await render(hovered: true), in: 0..<Self.sidebarWidth)
        try #require(!changed.isNull)
        // Колонка 250 pt с отступами 20 pt, подсветка выходит на 8 pt за содержимое: 226 pt.
        #expect(changed.width > 220)
        #expect(changed.minX < 20)
    }

    @Test func disabledCloneButtonIsNotHighlighted() async throws {
        let idle = try await render(hovered: false, isCloning: false)
        let both = difference(idle, try await render(hovered: true), in: 0..<Self.sidebarWidth)
        try #require(!both.isNull, "кнопки Welcome подсвечиваются")
        let cloningIdle = try await render(hovered: false, isCloning: true)
        let cloningHovered = try await render(hovered: true, isCloning: true)
        // Индикатор клонирования внизу колонки анимирован: смотрим только область кнопок.
        let scale = CGFloat(cloningIdle.pixelsWide) / Self.size.width
        var changed = CGRect.null
        for py in 0..<Int((both.maxY + 4) * scale) {
            for px in 0..<Int(Self.sidebarWidth * scale) where cloningIdle.colorAt(x: px, y: py) != cloningHovered.colorAt(x: px, y: py) {
                changed = changed.union(CGRect(x: CGFloat(px) / scale, y: CGFloat(py) / scale, width: 1 / scale, height: 1 / scale))
            }
        }
        try #require(!changed.isNull, "кнопка Open подсвечивается и во время клонирования")
        #expect(changed.maxY < both.maxY - 10)
    }

    @Test func recentProjectRowsHighlightUnderPointer() async throws {
        let recent = [ProjectLocation(path: "/tmp/alpha"), ProjectLocation(path: "/tmp/beta")]
        let idle = try await render(hovered: false, recent: recent)
        let hovered = try await render(hovered: true, recent: recent)
        let changed = difference(idle, hovered, in: (Self.sidebarWidth + 10)..<Self.size.width)
        try #require(!changed.isNull)
        #expect(changed.width > 250)
    }
}
