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

    /// Команда «Hosting Accounts…» в меню Git.
    var accountsCommand: Command {
        Command(id: .hostingAccounts, title: "Hosting Accounts…", menu: MenuPlacement(.git, group: 9, order: 100)) {
            [weak self] _ in self?.showHostingAccounts()
        }
    }

    private func showHostingAccounts() {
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
}

extension CommandID {
    static let hostingAccounts: CommandID = "hostingAccounts"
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
