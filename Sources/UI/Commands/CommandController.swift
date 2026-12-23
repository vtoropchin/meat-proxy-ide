import AppKit
import Core

/// Доставка команд: строит главное меню из реестра и keymap, выполняет команды из меню
/// и по сочетаниям, проверяет их доступность. Двойное нажатие модификатора (⇧⇧), которое меню
/// не умеет, ловит монитор клавиатуры. Живёт всё время работы приложения: монитор не снимается.
@MainActor
public final class CommandController: NSObject, NSMenuItemValidation {
    public let registry: CommandRegistry
    public let catalog: CommandCatalog
    private let context: @MainActor () -> CommandContext
    private var detector = DoubleTapDetector()
    private var monitor: Any?

    /// `context` вызывается на каждый вызов и проверку команды: так команда видит текущее окно.
    public init(registry: CommandRegistry, keymap: Keymap, context: @escaping @MainActor () -> CommandContext) {
        self.registry = registry
        self.catalog = registry.catalog(keymap: keymap)
        self.context = context
        super.init()
        // Собранный в Main реестр не покрыт тестами: конфликт команд параллельных функций
        // виден в журнале любой сборки и останавливает debug-сборку.
        let issues = catalog.issues
        if !issues.isEmpty {
            NSLog("MeatProxyIDE command registration issues: %@", String(describing: issues))
            assertionFailure("Command registration issues: \(issues)")
        }
    }

    // MARK: Выполнение

    public func isEnabled(_ id: CommandID) -> Bool {
        switch registry.command(for: id)?.action {
        case .perform(let isEnabled, _): isEnabled(context())
        case .responder(let selector): NSApp.target(forAction: selector) != nil
        case .unavailable, nil: false
        }
    }

    /// Выполнить команду, если она доступна. Возвращает, выполнена ли она.
    @discardableResult
    public func perform(_ id: CommandID) -> Bool {
        guard isEnabled(id), let command = registry.command(for: id) else { return false }
        switch command.action {
        case .perform(_, let run): run(context())
        case .responder(let selector): NSApp.sendAction(selector, to: nil, from: self)
        case .unavailable: return false
        }
        return true
    }

    @objc func performMenuItem(_ sender: NSMenuItem) {
        guard let id = sender.commandID else { return }
        perform(id)
    }

    public func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        guard let id = menuItem.commandID else { return false }
        if let title = registry.command(for: id)?.contextTitle?(context()) { menuItem.title = title }
        return isEnabled(id)
    }

    // MARK: Меню

    /// Главное меню: меню верхнего уровня, группы через разделители, сочетания из keymap.
    /// Меню `.app` получает название продукта, меню `.window` становится `NSApp.windowsMenu`
    /// при установке через `install(appName:)`.
    public func makeMainMenu(appName: String) -> NSMenu {
        let mainMenu = NSMenu()
        for section in catalog.menus {
            let title = section.menu == .app ? appName : Self.menuTitle(section.menu)
            let submenu = NSMenu(title: title)
            for (index, group) in section.groups.enumerated() {
                if index > 0 { submenu.addItem(.separator()) }
                var nested: [String: NSMenu] = [:]
                for command in group {
                    let item = makeItem(for: command, appName: appName)
                    guard let name = command.spec.menu?.submenu else {
                        submenu.addItem(item)
                        Self.plusAlias(of: item).map(submenu.addItem)
                        continue
                    }
                    if let menu = nested[name] {
                        menu.addItem(item)
                        continue
                    }
                    let menu = NSMenu(title: name)
                    menu.addItem(item)
                    nested[name] = menu
                    let host = NSMenuItem(title: name, action: nil, keyEquivalent: "")
                    host.submenu = menu
                    submenu.addItem(host)
                }
            }
            let host = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            host.submenu = submenu
            mainMenu.addItem(host)
        }
        return mainMenu
    }

    /// Название меню в строке меню: `MenuID` — идентификатор, переводится только показ.
    static func menuTitle(_ menu: MenuID) -> String {
        switch menu {
        case .file: String(localized: "File", table: "UIWorkspace", comment: "Main menu title")
        case .edit: String(localized: "Edit", table: "UIWorkspace", comment: "Main menu title")
        case .view: String(localized: "View", table: "UIWorkspace", comment: "Main menu title")
        case .navigate: String(localized: "Navigate", table: "UIWorkspace", comment: "Main menu title")
        case .git: String(localized: "Git", table: "UIWorkspace", comment: "Main menu title")
        case .window: String(localized: "Window", table: "UIWorkspace", comment: "Main menu title")
        case .help: String(localized: "Help", table: "UIWorkspace", comment: "Main menu title")
        case MenuID("Refactor"): String(localized: "Refactor", table: "UIWorkspace", comment: "Main menu title")
        default: menu.rawValue
        }
    }

    private func makeItem(for command: ResolvedCommand, appName: String) -> NSMenuItem {
        let title = command.spec.title.replacingOccurrences(of: CommandSpec.appNamePlaceholder, with: appName)
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.identifier = NSUserInterfaceItemIdentifier(command.id.rawValue)
        switch registry.command(for: command.id)?.action {
        case .responder(let selector):
            item.action = selector  // цель — цепочка ответчиков
        default:
            item.action = #selector(performMenuItem(_:))
            item.target = self
        }
        switch command.shortcut {
        case .stroke(let stroke):
            if let equivalent = KeyEquivalent(stroke) {
                item.keyEquivalent = equivalent.key
                item.keyEquivalentModifierMask = equivalent.modifiers
            }
        case .doubleTap:
            // Меню не показывает жест: сочетание — в названии, срабатывает через монитор.
            item.title += "  (\(command.shortcut?.displayText ?? ""))"
        case nil:
            break
        }
        return item
    }

    /// «+» набирают с ⇧, а меню сравнивает символ: скрытый двойник принимает ту же клавишу без ⇧ (⌘=).
    private static func plusAlias(of item: NSMenuItem) -> NSMenuItem? {
        guard item.keyEquivalent == "+", let alias = item.copy() as? NSMenuItem else { return nil }
        alias.keyEquivalent = "="
        alias.isHidden = true
        alias.allowsKeyEquivalentWhenHidden = true
        return alias
    }

    // MARK: Установка

    /// Главное меню приложения и монитор двойных нажатий.
    public func install(appName: String) {
        let menu = makeMainMenu(appName: appName)
        NSApp.mainMenu = menu
        NSApp.windowsMenu = menu.items.first { $0.title == Self.menuTitle(.window) }?.submenu
        startDoubleTapMonitor()
    }

    private func startDoubleTapMonitor() {
        guard monitor == nil, catalog.commands.contains(where: { if case .doubleTap = $0.shortcut { true } else { false } })
        else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged, .keyDown]) { [weak self] event in
            MainActor.assumeIsolated { self?.handle(event) }
            return event
        }
    }

    func handle(_ event: NSEvent) {
        let detected: ModifierKey? = switch event.type {
        case .flagsChanged: detector.handle(.modifiers(KeyModifiers(event.modifierFlags), at: event.timestamp))
        case .keyDown: detector.handle(.keyDown(at: event.timestamp))
        default: nil
        }
        if let detected, let command = catalog.command(forDoubleTap: detected) {
            perform(command.id)
        }
    }
}

extension NSMenuItem {
    /// ID команды пункта меню, построенного `CommandController`.
    public var commandID: CommandID? {
        identifier.map { CommandID(rawValue: $0.rawValue) }
    }
}

extension KeyModifiers {
    private static let pairs: [(KeyModifiers, NSEvent.ModifierFlags)] = [
        (.control, .control), (.option, .option), (.shift, .shift), (.command, .command),
    ]

    init(_ flags: NSEvent.ModifierFlags) {
        self = Self.pairs.reduce(into: []) { result, pair in
            if flags.contains(pair.1) { result.insert(pair.0) }
        }
    }

    var eventFlags: NSEvent.ModifierFlags {
        Self.pairs.reduce(into: []) { result, pair in
            if contains(pair.0) { result.insert(pair.1) }
        }
    }
}

/// Сочетание в терминах `NSMenuItem`: `keyEquivalent` и маска модификаторов.
struct KeyEquivalent: Equatable {
    let key: String
    let modifiers: NSEvent.ModifierFlags

    init?(_ stroke: KeyStroke) {
        guard stroke.key.isValid, let key = Self.key(for: stroke.key) else { return nil }
        self.key = key
        modifiers = stroke.modifiers.eventFlags
    }

    private static func key(for key: Key) -> String? {
        switch key {
        case .character(let text): text
        case .function(let number): scalar(NSF1FunctionKey + number - 1)
        case .escape: "\u{1b}"
        case .enter: "\r"
        case .tab: "\t"
        case .delete: "\u{8}"
        case .space: " "
        case .left: scalar(NSLeftArrowFunctionKey)
        case .right: scalar(NSRightArrowFunctionKey)
        case .up: scalar(NSUpArrowFunctionKey)
        case .down: scalar(NSDownArrowFunctionKey)
        }
    }

    private static func scalar(_ value: Int) -> String? {
        UnicodeScalar(value).map { String(Character($0)) }
    }
}
