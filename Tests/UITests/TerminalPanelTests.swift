import AppKit
import Core
import Foundation
import Testing
@testable import UI

@Suite struct TerminalPaletteTests {
    @Test(arguments: ThemeAppearance.allCases)
    func paletteHasSixteenANSIColorsAndEditorColors(_ appearance: ThemeAppearance) {
        let palette = TerminalPalette.palette(for: appearance)
        let theme = ThemePalette.palette(for: appearance)
        #expect(palette.ansi.count == 16)
        #expect(Set(palette.ansi).count == 16)
        #expect(palette.background == theme.color(for: .editorBackground))
        #expect(palette.foreground == theme.color(for: .syntaxPlain))
    }

    @Test(arguments: ThemeAppearance.allCases)
    func textAndChromaticColorsAreReadableOnBackground(_ appearance: ThemeAppearance) {
        let palette = TerminalPalette.palette(for: appearance)
        #expect(palette.foreground.contrastRatio(with: palette.background) >= 4.5)
        // red, green, yellow, blue, magenta, cyan — вывод npm/git/тестов.
        for index in 1...6 {
            #expect(palette.ansi[index].contrastRatio(with: palette.background) >= 3, "ANSI \(index)")
        }
    }
}

@MainActor
@Suite struct TerminalPanelTests {
    private let launch = TerminalLaunch(
        executable: "/bin/sh", argv0: "sh", arguments: [], environment: [:], currentDirectory: "/")

    @Test func startsWithOneLocalTab() {
        let panel = TerminalPanelView(launch: launch, startsProcesses: false)
        #expect(panel.tabs.tabs.map(\.title) == ["Local"])
        #expect(panel.selectedTerminal != nil)
    }

    @Test func onlySelectedTabIsVisible() throws {
        let panel = TerminalPanelView(launch: launch, startsProcesses: false)
        let first = try #require(panel.selectedTerminal)
        panel.openTab()
        let second = try #require(panel.selectedTerminal)
        #expect(first.isHidden)
        #expect(!second.isHidden)
        #expect(panel.tabs.tabs.map(\.title) == ["Local", "Local (2)"])
    }

    @Test func closingTabRemovesItsTerminal() throws {
        let panel = TerminalPanelView(launch: launch, startsProcesses: false)
        let first = try #require(panel.tabs.selectedID)
        let firstView = try #require(panel.selectedTerminal)
        panel.openTab()
        panel.closeTab(first)
        #expect(firstView.superview == nil)
        #expect(panel.tabs.tabs.map(\.title) == ["Local (2)"])
        #expect(panel.selectedTerminal?.isHidden == false)
    }

    @Test func activatingEmptyPanelOpensNewTab() throws {
        let panel = TerminalPanelView(launch: launch, startsProcesses: false)
        panel.closeTab(try #require(panel.tabs.selectedID))
        #expect(panel.tabs.isEmpty)
        panel.activate()
        #expect(panel.tabs.tabs.map(\.title) == ["Local"])
        #expect(panel.selectedTerminal != nil)
        panel.activate()
        #expect(panel.tabs.tabs.count == 1, "with tabs, activate only focuses")
    }

    @Test func descriptorRegistersTerminalInBottomZone() {
        let descriptor = PanelDescriptor.terminalPanel { _ in launch }
        let registry = PanelRegistry.standard.registering([descriptor])
        #expect(registry.descriptor(for: .terminal)?.title == "Terminal")
        #expect(registry.panels(in: .bottom).first?.id == .terminal)
    }

    @Test func shellRunsInProjectWithEnvironmentAndTabClosesOnExit() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("terminal-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let marker = directory.appendingPathComponent("out").path
        let launch = TerminalLaunch(
            executable: "/bin/sh", argv0: "-sh",
            arguments: ["-c", "printf '%s|%s|%s' \"$PWD\" \"$TERM\" \"$0\" > out; printf '\\033[31mred\\033[0m'"],
            environment: TerminalLaunch.loginShell(
                in: ProjectLocation(path: directory.path), environment: ["PATH": "/usr/bin:/bin"], accountShell: "/bin/sh"
            ).environment,
            currentDirectory: directory.path)
        let panel = TerminalPanelView(launch: launch)
        #expect(panel.tabs.tabs.count == 1)

        for _ in 0..<100 where !panel.tabs.isEmpty {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(panel.tabs.isEmpty, "the tab closes when its shell exits")
        let output = try String(contentsOfFile: marker, encoding: .utf8)
        let realDirectory = directory.resolvingSymlinksInPath().path
        let parts = output.split(separator: "|").map(String.init)
        #expect(parts.count == 3)
        #expect(parts.first.map { $0 == directory.path || $0 == realDirectory } == true)
        #expect(parts.dropFirst().first == "xterm-256color")
        #expect(parts.last == "-sh")
    }

    @Test func commandOutputAppearsInTheTerminal() async throws {
        let launch = TerminalLaunch(
            executable: "/bin/sh", argv0: "-sh",
            arguments: ["-c", "git --version; printf 'done-marker'; sleep 5"],
            environment: TerminalLaunch.loginShell(
                in: ProjectLocation(path: "/"), environment: ["PATH": "/usr/bin:/bin"], accountShell: "/bin/sh"
            ).environment,
            currentDirectory: "/")
        let panel = TerminalPanelView(launch: launch)
        defer { panel.hangUpAll() }
        let terminal = try #require(panel.selectedTerminal)
        var text = ""
        for _ in 0..<100 {
            terminal.selectAll()
            text = terminal.getSelection() ?? ""
            if text.contains("done-marker") { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(text.contains("git version"))
        #expect(text.contains("done-marker"))
    }

    @Test(arguments: ThemeAppearance.allCases)
    func terminalTakesThemeColorsOfItsAppearance(_ appearance: ThemeAppearance) throws {
        let panel = TerminalPanelView(launch: launch, startsProcesses: false)
        panel.appearance = NSAppearance(named: appearance == .dark ? .darkAqua : .aqua)
        panel.viewDidChangeEffectiveAppearance()
        let terminal = try #require(panel.selectedTerminal)
        let palette = TerminalPalette.palette(for: appearance)
        #expect(terminal.nativeBackgroundColor == palette.background.nsColor)
        #expect(terminal.nativeForegroundColor == palette.foreground.nsColor)
        #expect(terminal.caretColor == palette.caret.nsColor)
    }
}

@MainActor
@Suite struct TerminalCommandsTests {
    @Test func installsOptionF12UnderViewToolWindowsAfterEdit() throws {
        let menu = NSMenu()
        for title in ["App", "File", "Edit", "Window"] {
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            item.submenu = NSMenu(title: title)
            menu.addItem(item)
        }
        TerminalCommands.install(in: menu, target: nil)
        TerminalCommands.install(in: menu, target: nil)

        #expect(menu.items.map(\.title) == ["App", "File", "Edit", "View", "Window"])
        let toolWindows = try #require(menu.item(withTitle: "View")?.submenu?.item(withTitle: "Tool Windows")?.submenu)
        #expect(toolWindows.items.map(\.title) == ["Terminal"], "installed once")
        let item = try #require(toolWindows.item(withTitle: "Terminal"))
        #expect(item.keyEquivalent == String(Character(UnicodeScalar(UInt16(NSF12FunctionKey))!)))
        #expect(item.keyEquivalentModifierMask == [.option])
        #expect(item.action == #selector(WindowManager.toggleTerminal(_:)))
    }

    @Test func reusesExistingViewMenu() {
        let menu = NSMenu()
        let view = NSMenuItem(title: "View", action: nil, keyEquivalent: "")
        view.submenu = NSMenu(title: "View")
        view.submenu?.addItem(withTitle: "Appearance", action: nil, keyEquivalent: "")
        menu.addItem(view)
        TerminalCommands.install(in: menu, target: nil)
        #expect(menu.items.map(\.title) == ["View"])
        #expect(view.submenu?.items.map(\.title) == ["Appearance", "Tool Windows"])
    }
}

