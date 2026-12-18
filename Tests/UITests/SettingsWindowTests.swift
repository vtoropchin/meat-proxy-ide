import AppKit
import Core
import Testing
@testable import UI

/// Команда «Settings…» и окно настроек. Каталогов в тестах нет: тексты — английские ключи.
@MainActor
@Suite struct SettingsWindowTests {
    private final class Store: AppLanguageStore {
        var value: [String]?
        func loadAppleLanguages() -> [String]? { value }
        func saveAppleLanguages(_ languages: [String]?) { value = languages }
    }

    @Test func settingsIsFirstInTheAppMenuWithCommandComma() throws {
        var opened = 0
        let registry = CommandRegistry.standard.registering([.settings { opened += 1 }])
        #expect(registry.catalog(keymap: .jetBrainsMacOS).issues.isEmpty)
        let controller = CommandController(registry: registry, keymap: .jetBrainsMacOS) {
            CommandContext(windows: nil, projectWindow: nil)
        }
        let menu = controller.makeMainMenu(appName: "App")
        let appMenu = try #require(menu.items.first?.submenu)
        let item = try #require(appMenu.items.first)
        #expect(item.commandID == .settings)
        #expect(item.title == "Settings…")
        #expect(item.keyEquivalent == "," && item.keyEquivalentModifierMask == [.command])
        #expect(appMenu.items[1].isSeparatorItem)
        #expect(controller.validateMenuItem(item))
        #expect(controller.perform(.settings))
        #expect(opened == 1)
    }

    @Test func restartAlertOffersRestartFirst() {
        let alert = SettingsWindowController.makeRestartAlert(appName: "App")
        #expect(alert.buttons.map(\.title) == ["Restart Now", "Later"])
        #expect(alert.informativeText.contains("App"))
    }

    @Test func windowIsTitledSettings() {
        let controller = SettingsWindowController(
            appName: "App", model: LanguageSettingsModel(store: Store()), restart: {})
        #expect(controller.window?.title == "Settings")
    }

    @Test func sidebarListsSectionsWithIcons() {
        #expect(SettingsSection.allCases.map(\.title) == ["General", "Git"])
        for section in SettingsSection.allCases {
            #expect(NSImage(systemSymbolName: section.systemImage, accessibilityDescription: nil) != nil)
        }
    }

    @Test func windowIsResizableWithHiddenTitle() throws {
        let controller = SettingsWindowController(
            appName: "App", model: LanguageSettingsModel(store: Store()), restart: {})
        let window = try #require(controller.window)
        #expect(window.styleMask.contains(.fullSizeContentView))
        #expect(window.styleMask.contains(.resizable))
        #expect(window.titleVisibility == .hidden)
    }
}
