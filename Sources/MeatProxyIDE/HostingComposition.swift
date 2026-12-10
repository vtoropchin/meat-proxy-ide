import AppKit
import Core
import Foundation
import Git
import Hosting
import UI

/// Сборка адаптеров хостингов и команда «Hosting Accounts…» (Main).
@MainActor
final class HostingComposition: NSObject {
    let settings = UserDefaultsHostingSettings()
    let tokenStore = KeychainTokenStore()
    private(set) lazy var service: HostingAccountsService = {
        let settings = settings
        // gh/glab видят то же окружение login-оболочки, что и git (PATH, HOME, GH_HOST…).
        let environment = gitEnvironment
        let runner = CLIRunner(environment: { await environment.baseEnvironment() })
        let transport = URLSessionTransport(pinnedCertificates: { settings.load().pinnedCertificates })
        return HostingAccountsService(
            tokens: HostingTokenChain([
                CLITokenProvider(kind: .github, runner: runner),
                CLITokenProvider(kind: .gitlab, runner: runner),
                tokenStore,
            ]),
            accounts: HostingAPIAccountReader(transport: transport),
            settings: { settings.load() })
    }()
    private let git: any RepositoryLocating
    private let gitEnvironment: GitEnvironment
    private var windows: [HostingAccountsWindowController] = []

    init(git: any RepositoryLocating, environment: GitEnvironment) {
        self.git = git
        gitEnvironment = environment
    }

    /// Пункт «Hosting Accounts…» в меню Git (меню создаётся, если его ещё нет).
    func installMenuItem() {
        let mainMenu = NSApp.mainMenu ?? Self.makeMinimalMainMenu()
        let gitMenu: NSMenu
        if let existing = mainMenu.item(withTitle: "Git")?.submenu {
            gitMenu = existing
        } else {
            gitMenu = NSMenu(title: "Git")
            let item = NSMenuItem(title: "Git", action: nil, keyEquivalent: "")
            item.submenu = gitMenu
            mainMenu.addItem(item)
        }
        let item = NSMenuItem(title: "Hosting Accounts…", action: #selector(showHostingAccounts(_:)), keyEquivalent: "")
        item.target = self
        gitMenu.addItem(item)
        NSApp.mainMenu = mainMenu
    }

    @objc private func showHostingAccounts(_ sender: Any?) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Show Accounts"
        panel.message = "Choose a git repository"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { await open(path: url.path) }
    }

    func open(path: String) async {
        do {
            let root = try await git.repositoryRoot(containing: path)
            let client = git.client(for: root)
            let model = HostingAccountsModel(
                title: root.name, remotes: { try await client.remotes() }, service: service, tokenStore: tokenStore,
                settings: settings)
            let controller = HostingAccountsWindowController(model: model)
            windows.append(controller)
            controller.showWindow(nil)
        } catch {
            let alert = NSAlert()
            alert.messageText = "Not a git repository"
            alert.informativeText = path
            alert.runModal()
        }
    }

    /// Меню приложения с «Quit», пока полное главное меню не собрано отдельной задачей.
    private static func makeMinimalMainMenu() -> NSMenu {
        let mainMenu = NSMenu()
        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "Quit", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        mainMenu.addItem(appItem)
        return mainMenu
    }
}

/// Настройки хостингов в UserDefaults (JSON под одним ключом).
struct UserDefaultsHostingSettings: HostingSettingsStoring, @unchecked Sendable {
    // UserDefaults потокобезопасен; @unchecked — он не помечен Sendable.
    private let defaults: UserDefaults
    private let key: String

    init(defaults: UserDefaults = .standard, key: String = "hosting.settings") {
        self.defaults = defaults
        self.key = key
    }

    func load() -> HostingSettings {
        guard let data = defaults.data(forKey: key),
            let settings = try? JSONDecoder().decode(HostingSettings.self, from: data)
        else { return HostingSettings() }
        return settings
    }

    func save(_ settings: HostingSettings) {
        guard let data = try? JSONEncoder().encode(settings) else { return }
        defaults.set(data, forKey: key)
    }
}
