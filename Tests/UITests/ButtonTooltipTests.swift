import AppKit
import Core
import Testing
@testable import UI

/// Защита от регрессии: у каждой кнопки без видимого названия (значок, флажок без текста) есть
/// подсказка и название для VoiceOver. Правило — `docs/panels.md`, «Кнопки без текста».
@MainActor
enum ButtonTooltipAudit {
    /// Все вью поддерева, включая сам корень.
    static func views(in root: NSView) -> [NSView] {
        [root] + root.subviews.flatMap { views(in: $0) }
    }

    /// Кнопки поддерева без видимого названия: значок без текста (`.imageOnly` скрывает название,
    /// у `NSButton()` оно «Button» по умолчанию) или флажок с пустым названием.
    static func textlessButtons(in root: NSView) -> [NSButton] {
        views(in: root).compactMap { $0 as? NSButton }.filter {
            // Треугольники раскрытия `NSOutlineView` рисует система: у них нет своего названия.
            $0.identifier?.rawValue != "NSOutlineViewDisclosureButtonKey"
                && ($0.imagePosition == .imageOnly || ($0.title.isEmpty && $0.attributedTitle.string.isEmpty))
        }
    }

    /// Кнопки-значки: только изображение, без названия. У флажков изображение есть, но позиция
    /// другая (`.imageLeft`), поэтому они не попадают сюда.
    static func iconButtons(in root: NSView) -> [NSButton] {
        textlessButtons(in: root).filter { $0.image != nil && $0.imagePosition == .imageOnly }
    }

    /// Нарушения правила подсветки: кнопка-значок, которая не `HoverIconButton` (`docs/panels.md`).
    static func hoverViolations(in root: NSView) -> [String] {
        iconButtons(in: root).filter { !($0 is HoverIconButton) }.map {
            "not a HoverIconButton: \($0.image?.accessibilityDescription ?? "\(type(of: $0))")"
        }
    }

    /// Нарушения: кнопки без подсказки или без названия для VoiceOver (описание кнопки и вью).
    static func violations(in root: NSView) -> [String] {
        textlessButtons(in: root).flatMap { button -> [String] in
            let name = button.image?.accessibilityDescription ?? "\(type(of: button)) in \(button.superview.map { "\(type(of: $0))" } ?? "-")"
            var problems: [String] = []
            if (button.toolTip ?? "").isEmpty { problems.append("no tooltip: \(name)") }
            if (button.accessibilityLabel() ?? "").isEmpty { problems.append("no accessibility label: \(name)") }
            return problems
        }
    }
}

@MainActor
@Suite struct ButtonTooltipTests {
    // MARK: Сам аудит

    @Test func auditFlagsTextlessButtonsWithoutTooltip() {
        let root = NSView()
        let bare = NSButton(checkboxWithTitle: "", target: nil, action: nil)
        let described = NSButton(checkboxWithTitle: "", target: nil, action: nil)
        described.toolTip = "Include in Commit"
        described.setAccessibilityLabel("Include in Commit")
        let titled = NSButton(title: "Commit", target: nil, action: nil)
        [bare, described, titled].forEach(root.addSubview)

        #expect(ButtonTooltipAudit.textlessButtons(in: root).count == 2)
        #expect(ButtonTooltipAudit.violations(in: root).count == 2)
        bare.removeFromSuperview()
        #expect(ButtonTooltipAudit.violations(in: root).isEmpty)
    }

    // MARK: Текст подсказок

    @Test func tooltipTextAppendsShortcutOnlyWhenKeymapHasOne() {
        #expect(ButtonTooltip.text("Close Tab", command: .closeTab) == "Close Tab (⌘W)")
        #expect(ButtonTooltip.text("Show Diff", command: .showDiff) == "Show Diff (⌘D)")
        #expect(ButtonTooltip.text("Rollback…", command: .rollback) == "Rollback… (⌥⌘Z)")
        #expect(ButtonTooltip.text("Refresh") == "Refresh")
        #expect(ButtonTooltip.text("Fetch", command: "branchesFetch") == "Fetch")
    }

    /// Сочетания в подсказках совпадают с итоговыми сочетаниями реестра команд приложения.
    @Test func toolWindowTooltipsMatchRegistryShortcuts() throws {
        let catalog = CommandRegistry.standard.catalog(keymap: .jetBrainsMacOS)
        let panels = PanelRegistry.standard
        let expected: [(PanelID, CommandID)] = [
            (.project, .projectToolWindow), (.commit, .commitToolWindow), (.find, .findToolWindow),
            (.gitLog, .gitToolWindow), (.terminal, .terminalToolWindow),
        ]
        for (panel, command) in expected {
            let descriptor = try #require(panels.descriptor(for: panel))
            let shortcut = try #require(catalog.shortcut(for: command))
            #expect(ButtonTooltip.toolWindow(descriptor) == "\(descriptor.title) (\(shortcut.displayText))")
        }
        let pullRequests = PanelDescriptor.placeholder(.pullRequests, "Pull Requests", .left, order: 300, symbol: "arrow.triangle.pull")
        #expect(ButtonTooltip.toolWindow(pullRequests) == "Pull Requests")
        #expect(catalog.shortcut(for: .closeTab) == Keymap.jetBrainsMacOS.shortcut(for: .closeTab))
    }

    // MARK: Вьюер диффа

    private static let diff = FileDiff(
        oldPath: "f.txt", newPath: "f.txt", change: .modified, oldMode: "100644", newMode: "100644",
        hunks: [DiffHunk(oldStart: 1, oldCount: 5, newStart: 1, newCount: 5, lines: [
            DiffLine(.context, "a"), DiffLine(.removed, "b"), DiffLine(.added, "B"), DiffLine(.context, "c"),
            DiffLine(.removed, "d"), DiffLine(.context, "e"),
        ])])

    private func makeViewer() throws -> (NSWindow, DiffViewerView, DiffGutterView) {
        let size = NSSize(width: 900, height: 600)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let viewer = DiffViewerView(frame: NSRect(origin: .zero, size: size))
        window.contentView = viewer
        viewer.show(DiffDocument(diff: Self.diff), selectionEnabled: true)
        viewer.layoutSubtreeIfNeeded()
        let gutter = try #require(ButtonTooltipAudit.views(in: viewer).compactMap { $0 as? DiffGutterView }.first)
        return (window, viewer, gutter)
    }

    @Test func diffViewerButtonsHaveTooltipsAndLabels() throws {
        let (_, viewer, _) = try makeViewer()
        let buttons = ButtonTooltipAudit.textlessButtons(in: viewer)
        #expect(buttons.map(\.toolTip) == ["Previous Difference (⇧F7)", "Next Difference (F7)", "Jump to Source (F4)"])
        #expect(buttons.map { $0.accessibilityLabel() } == ["Previous Difference", "Next Difference", "Jump to Source"])
        #expect(ButtonTooltipAudit.violations(in: viewer).isEmpty)
        #expect(ButtonTooltipAudit.iconButtons(in: viewer).count == 3)
        #expect(ButtonTooltipAudit.hoverViolations(in: viewer).isEmpty)
    }

    @Test func gutterHasOneTooltipPerCheckboxAndNoneElsewhere() throws {
        let (_, _, gutter) = try makeViewer()
        #expect(gutter.blocks.count == 2)
        #expect(gutter.checkboxToolTipRects == gutter.blocks.indices.map { gutter.checkboxRect(forBlock: $0) })
        for index in gutter.blocks.indices {
            let rect = gutter.checkboxRect(forBlock: index)
            #expect(gutter.checkboxToolTip(at: NSPoint(x: rect.midX, y: rect.midY)) == "Include in Commit")
        }
        // Между флажками и над пустой частью жёлоба подсказки нет.
        #expect(gutter.checkboxToolTip(at: NSPoint(x: 1, y: gutter.bounds.maxY - 1)) == nil)
        #expect(gutter.checkboxToolTip(at: NSPoint(x: gutter.bounds.midX, y: gutter.checkboxRect(forBlock: 0).maxY + 1)) == nil)
        #expect(gutter.view(gutter, stringForToolTip: 0, point: .zero, userData: nil) == "Include in Commit")
    }

    @Test func gutterTooltipsFollowScrollAndSelectionMode() throws {
        let (_, viewer, gutter) = try makeViewer()
        let first = gutter.checkboxRect(forBlock: 0)
        gutter.scrollOffset = 5
        #expect(gutter.checkboxToolTipRects.first == first.offsetBy(dx: 0, dy: -5))
        // Блок целиком выше видимой области — без подсказки.
        gutter.scrollOffset = 10_000
        #expect(gutter.checkboxToolTipRects.isEmpty)
        gutter.scrollOffset = 0
        #expect(gutter.checkboxToolTipRects.count == 2)
        // Просмотр без выбора (диф коммита): флажков нет — подсказок тоже.
        viewer.show(DiffDocument(diff: Self.diff), selectionEnabled: false)
        #expect(gutter.checkboxToolTipRects.isEmpty)
        #expect(gutter.checkboxToolTip(at: NSPoint(x: first.midX, y: first.midY)) == nil)
    }
}
