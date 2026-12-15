import Core
import Testing

@Suite struct ShortcutTests {
    @Test func displayTextUsesMacOSModifierOrder() {
        #expect(Shortcut.stroke("k", [.command, .shift]).displayText == "⇧⌘K")
        #expect(Shortcut.stroke("z", [.command, .option]).displayText == "⌥⌘Z")
        #expect(Shortcut.stroke(.function(12), [.option]).displayText == "⌥F12")
        #expect(Shortcut.stroke("1", [.command, .control, .option, .shift]).displayText == "⌃⌥⇧⌘1")
        #expect(Shortcut.doubleTap(.shift).displayText == "⇧⇧")
    }

    @Test func characterKeysAreNormalizedToLowercase() {
        #expect(Shortcut.stroke("K", [.command]) == Shortcut.stroke("k", [.command]))
        #expect(KeyStroke(key: "F", modifiers: [.command]).key == .character("f"))
    }

    @Test func functionKeysAreLimitedToRealKeys() {
        #expect(Key.function(0).isValid == false)
        #expect(Key.function(21).isValid == false)
        #expect(Key.function(12).isValid)
        #expect(Key.character("ab").isValid == false)
        #expect(Key.character("").isValid == false)
        // Пробел, Tab и Return — отдельные клавиши, иначе одно сочетание имеет два значения.
        #expect(Key.character(" ").isValid == false)
        #expect(Key.character("\t").isValid == false)
        #expect(Key.character("\r").isValid == false)
        #expect(Key.space.isValid)
    }
}

@Suite struct KeymapTests {
    /// Привязки JetBrains macOS, перечисленные в задаче как обязательные для MVP.
    @Test func jetBrainsPresetHasMVPBindings() {
        let keymap = Keymap.jetBrainsMacOS
        #expect(keymap.shortcut(for: .commit) == .stroke("k", [.command]))
        #expect(keymap.shortcut(for: .push) == .stroke("k", [.command, .shift]))
        #expect(keymap.shortcut(for: .updateProject) == .stroke("t", [.command]))
        #expect(keymap.shortcut(for: .searchEverywhere) == .doubleTap(.shift))
        #expect(keymap.shortcut(for: .findInFiles) == .stroke("f", [.command, .shift]))
        #expect(keymap.shortcut(for: .recentFiles) == .stroke("e", [.command]))
        #expect(keymap.shortcut(for: .terminalToolWindow) == .stroke(.function(12), [.option]))
        #expect(keymap.shortcut(for: .projectToolWindow) == .stroke("1", [.command]))
        #expect(keymap.shortcut(for: .selectOpenedFile) == .stroke(.function(1), [.option]))
        #expect(keymap.shortcut(for: .gitToolWindow) == .stroke("9", [.command]))
        #expect(keymap.shortcut(for: .showDiff) == .stroke("d", [.command]))
        #expect(keymap.shortcut(for: .closeTab) == .stroke("w", [.command]))
        #expect(keymap.shortcut(for: .closeProject) == .stroke("w", [.command, .shift]))
    }

    @Test func jetBrainsPresetHasNoConflicts() {
        #expect(Keymap.jetBrainsMacOS.conflicts.isEmpty)
    }

    @Test func conflictsGroupCommandsSharingAShortcut() {
        let keymap = Keymap(bindings: [
            "a": .stroke("k", [.command]),
            "b": .stroke("K", [.command]),
            "c": .stroke("k", [.command, .shift]),
        ])
        #expect(keymap.conflicts == [ShortcutConflict(shortcut: .stroke("k", [.command]), commands: ["a", "b"])])
    }

}

@Suite struct CommandCatalogTests {
    private func spec(
        _ id: CommandID, _ menu: MenuID?, group: Int = 0, order: Int = 0, shortcut: Shortcut? = nil
    ) -> CommandSpec {
        CommandSpec(
            id: id, title: id.rawValue, menu: menu.map { MenuPlacement($0, group: group, order: order) },
            defaultShortcut: shortcut)
    }

    @Test func keymapBindingWinsOverDefaultShortcut() {
        let catalog = CommandCatalog(
            specs: [spec("x", .git, shortcut: .stroke("x", [.command])), spec("y", .git, shortcut: .stroke("y", [.command]))],
            keymap: Keymap(bindings: ["x": .stroke("j", [.command])]))
        #expect(catalog.shortcut(for: "x") == .stroke("j", [.command]))
        #expect(catalog.shortcut(for: "y") == .stroke("y", [.command]))
        #expect(catalog.shortcut(for: "missing") == nil)
    }

    @Test func menusFollowStandardOrderThenGroupsThenOrderThenID() {
        let catalog = CommandCatalog(
            specs: [
                spec("push", .git, group: 1, order: 100),
                spec("commit", .git, group: 0, order: 100),
                spec("b", .git, group: 1, order: 50),
                spec("a", .git, group: 1, order: 50),
                spec("open", .file),
                spec("hidden", nil),
                spec("custom", MenuID("Tools")),
            ],
            keymap: Keymap(bindings: [:]))
        #expect(catalog.menus.map(\.menu) == [.file, .git, MenuID("Tools")])
        let withWindow = CommandCatalog(specs: [spec("min", .window), spec("custom", MenuID("Tools")), spec("help", .help)], keymap: Keymap(bindings: [:]))
        #expect(withWindow.menus.map(\.menu) == [MenuID("Tools"), .window, .help])
        let git = catalog.menus[1]
        #expect(git.groups.map { $0.map(\.id) } == [["commit"], ["a", "b", "push"]])
    }

    @Test func reportsConflictsAmongResolvedShortcuts() {
        let catalog = CommandCatalog(
            specs: [spec("x", .git, shortcut: .stroke("k", [.command])), spec("y", .git)],
            keymap: Keymap(bindings: ["y": .stroke("k", [.command])]))
        #expect(catalog.issues == [.conflict(ShortcutConflict(shortcut: .stroke("k", [.command]), commands: ["x", "y"]))])
    }

    @Test func keymapBindingsOfUnregisteredCommandsAreNotConflicts() {
        let catalog = CommandCatalog(specs: [spec("x", .git)], keymap: Keymap(bindings: ["x": .stroke("k", [.command]), "ghost": .stroke("k", [.command])]))
        #expect(catalog.issues.isEmpty)
    }

    @Test func keyStrokeWithoutMenuIsUnreachable() {
        let catalog = CommandCatalog(
            specs: [spec("x", nil, shortcut: .stroke("k", [.command])), spec("y", nil, shortcut: .doubleTap(.shift))],
            keymap: Keymap(bindings: [:]))
        #expect(catalog.issues == [.strokeOutsideMenu("x")])
    }

    @Test func invalidKeyIsReported() {
        let catalog = CommandCatalog(specs: [spec("x", .git, shortcut: .stroke(.function(40), [.command]))], keymap: Keymap(bindings: [:]))
        #expect(catalog.issues == [.invalidShortcut("x")])
    }
}

@Suite struct DoubleTapDetectorTests {
    @Test func twoQuickShiftTapsFire() {
        var detector = DoubleTapDetector(interval: 0.4)
        #expect(detector.handle(.modifiers([.shift], at: 0.0)) == nil)
        #expect(detector.handle(.modifiers([], at: 0.05)) == nil)
        #expect(detector.handle(.modifiers([.shift], at: 0.20)) == nil)
        #expect(detector.handle(.modifiers([], at: 0.25)) == .shift)
    }

    @Test func slowSecondTapDoesNotFireButStartsANewSequence() {
        var detector = DoubleTapDetector(interval: 0.4)
        _ = detector.handle(.modifiers([.shift], at: 0.0))
        _ = detector.handle(.modifiers([], at: 0.05))
        _ = detector.handle(.modifiers([.shift], at: 1.0))
        #expect(detector.handle(.modifiers([], at: 1.05)) == nil)
        _ = detector.handle(.modifiers([.shift], at: 1.2))
        #expect(detector.handle(.modifiers([], at: 1.25)) == .shift)
    }

    @Test func keyPressBetweenTapsCancels() {
        var detector = DoubleTapDetector(interval: 0.4)
        _ = detector.handle(.modifiers([.shift], at: 0.0))
        _ = detector.handle(.keyDown(at: 0.02))  // ⇧A — набор текста, не жест
        _ = detector.handle(.modifiers([], at: 0.05))
        _ = detector.handle(.modifiers([.shift], at: 0.1))
        #expect(detector.handle(.modifiers([], at: 0.15)) == nil)
    }

    @Test func otherModifierHeldCancels() {
        var detector = DoubleTapDetector(interval: 0.4)
        _ = detector.handle(.modifiers([.shift], at: 0.0))
        _ = detector.handle(.modifiers([], at: 0.05))
        _ = detector.handle(.modifiers([.shift, .command], at: 0.1))
        _ = detector.handle(.modifiers([.shift], at: 0.12))
        #expect(detector.handle(.modifiers([], at: 0.15)) == nil)
    }

    @Test func tripleTapFiresOnlyOnce() {
        var detector = DoubleTapDetector(interval: 0.4)
        var fired = 0
        for step in 0..<3 {
            let start = Double(step) * 0.1
            if detector.handle(.modifiers([.shift], at: start)) != nil { fired += 1 }
            if detector.handle(.modifiers([], at: start + 0.03)) != nil { fired += 1 }
        }
        #expect(fired == 1)
    }

    @Test func longHoldIsNotATap() {
        var detector = DoubleTapDetector(interval: 0.4)
        _ = detector.handle(.modifiers([.shift], at: 0.0))
        _ = detector.handle(.modifiers([], at: 0.6))
        _ = detector.handle(.modifiers([.shift], at: 0.7))
        #expect(detector.handle(.modifiers([], at: 0.75)) == nil)
    }
}
