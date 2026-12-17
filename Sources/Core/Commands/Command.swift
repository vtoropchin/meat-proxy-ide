import Foundation

/// Устойчивый идентификатор команды (action в терминах JetBrains): ключ реестра и keymap.
public struct CommandID: RawRepresentable, Hashable, Codable, Sendable, ExpressibleByStringLiteral,
    CustomStringConvertible, Comparable
{
    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    public init(stringLiteral value: String) {
        self.rawValue = value
    }

    public var description: String { rawValue }

    public static func < (lhs: CommandID, rhs: CommandID) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

// Команды MVP. Новая функция может объявить свой ID рядом со своим кодом:
// `extension CommandID { static let blame: CommandID = "blame" }`.
extension CommandID {
    // Приложение и файл
    public static let hideApp: CommandID = "hideApp"
    public static let quit: CommandID = "quit"
    public static let openProject: CommandID = "openProject"
    public static let cloneRepository: CommandID = "cloneRepository"
    public static let welcomeScreen: CommandID = "welcomeScreen"
    /// ⌘W: вкладка редактора в окне проекта, в остальных окнах — само окно.
    public static let closeTab: CommandID = "closeTab"
    /// ⇧⌘W: окно проекта целиком.
    public static let closeProject: CommandID = "closeProject"
    // Правка
    public static let undo: CommandID = "undo"
    public static let redo: CommandID = "redo"
    public static let cut: CommandID = "cut"
    public static let copy: CommandID = "copy"
    public static let paste: CommandID = "paste"
    public static let selectAll: CommandID = "selectAll"
    public static let findInFiles: CommandID = "findInFiles"
    // Навигация
    public static let searchEverywhere: CommandID = "searchEverywhere"
    public static let recentFiles: CommandID = "recentFiles"
    public static let selectOpenedFile: CommandID = "selectOpenedFile"
    // Окна инструментов
    public static let projectToolWindow: CommandID = "projectToolWindow"
    public static let commitToolWindow: CommandID = "commitToolWindow"
    public static let gitToolWindow: CommandID = "gitToolWindow"
    public static let terminalToolWindow: CommandID = "terminalToolWindow"
    public static let findToolWindow: CommandID = "findToolWindow"
    // Git
    public static let commit: CommandID = "commit"
    public static let push: CommandID = "push"
    public static let updateProject: CommandID = "updateProject"
    public static let showDiff: CommandID = "showDiff"
    public static let rollback: CommandID = "rollback"
    // Браузер
    public static let openInDefaultBrowser: CommandID = "openInDefaultBrowser"
    // Окно
    public static let minimizeWindow: CommandID = "minimizeWindow"
}

/// Меню верхнего уровня. Стандартные меню идут в порядке `standardOrder`, новые — после них
/// по алфавиту названия.
public struct MenuID: RawRepresentable, Hashable, Codable, Sendable, CustomStringConvertible {
    /// Название меню в строке меню. Меню приложения называется по продукту при сборке.
    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    public init(_ title: String) {
        self.rawValue = title
    }

    public var description: String { rawValue }

    public static let app = MenuID("App")
    public static let file = MenuID(String(localized: "File", table: "Core", comment: "Main menu title"))
    public static let edit = MenuID(String(localized: "Edit", table: "Core", comment: "Main menu title"))
    public static let view = MenuID(String(localized: "View", table: "Core", comment: "Main menu title"))
    public static let navigate = MenuID(String(localized: "Navigate", table: "Core", comment: "Main menu title"))
    public static let git = MenuID("Git")
    public static let window = MenuID(String(localized: "Window", table: "Core", comment: "Main menu title"))
    public static let help = MenuID(String(localized: "Help", table: "Core", comment: "Main menu title"))

    public static let standardOrder: [MenuID] = [.app, .file, .edit, .view, .navigate, .git, .window, .help]

    /// Ключ сортировки: стандартные меню — по `standardOrder` (индекс × 10), остальные — по имени
    /// с ключом на единицу меньше Window, то есть после Git и перед Window.
    var sortKey: (Int, String) {
        if let index = Self.standardOrder.firstIndex(of: self) {
            return (index * 10, "")
        }
        let window = Self.standardOrder.firstIndex(of: .window) ?? Self.standardOrder.count
        return (window * 10 - 1, rawValue)
    }
}

/// Место команды в меню: меню, группа (группы разделяются разделителем), порядок в группе и,
/// если нужно, подменю.
public struct MenuPlacement: Hashable, Sendable {
    public let menu: MenuID
    public let group: Int
    public let order: Int
    /// Название подменю внутри `menu`: команды группы с одним названием собираются в один пункт
    /// на месте первой из них; `nil` — пункт самого меню.
    public let submenu: String?

    public init(_ menu: MenuID, group: Int = 0, order: Int = 0, submenu: String? = nil) {
        self.menu = menu
        self.group = group
        self.order = order
        self.submenu = submenu
    }
}

/// Описание команды без поведения: то, что видно в меню и keymap.
/// Поведение (действие и доступность) задаёт доставка, где команда регистрируется.
public struct CommandSpec: Hashable, Sendable {
    public let id: CommandID
    public let title: String
    /// `nil` — команда вне меню (доступна только сочетанием, например ⇧⇧).
    public let menu: MenuPlacement?
    /// Сочетание, если keymap не задаёт своё.
    public let defaultShortcut: Shortcut?

    public init(id: CommandID, title: String, menu: MenuPlacement?, defaultShortcut: Shortcut? = nil) {
        self.id = id
        self.title = title
        self.menu = menu
        self.defaultShortcut = defaultShortcut
    }

    /// Подстановка в названии команды: заменяется названием продукта («Quit {app}»).
    public static let appNamePlaceholder = "{app}"
}
