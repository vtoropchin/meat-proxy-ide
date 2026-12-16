import AppKit
import Core
import Foundation
import Git
import Hosting
import UI

/// Сборка адаптеров хостингов и команда «Remotes…» (Main).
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
    private let gitEnvironment: GitEnvironment
    /// Открытые окна Remotes по окну проекта; запись удаляется при закрытии окна.
    private var windows: [ObjectIdentifier: RemotesWindow] = [:]

    private struct RemotesWindow {
        weak var context: ProjectContext?
        let controller: HostingAccountsWindowController
    }

    init(environment: GitEnvironment) {
        gitEnvironment = environment
    }

    /// Команда «Remotes…» в меню Git: окно remote текущего окна проекта.
    var remotesCommand: Command {
        .remotes { [weak self] context, projectWindow in
            self?.showRemotes(for: context, projectWindow: projectWindow)
        }
    }

    /// Окно Remotes проекта: одно на окно проекта, повторный вызов поднимает его и перечитывает.
    func showRemotes(for context: ProjectContext, projectWindow: NSWindow?) {
        let key = ObjectIdentifier(context)
        if let existing = windows[key], existing.context === context {
            existing.controller.present()
            Task { await existing.controller.model.reload() }
            return
        }
        guard let reader = context.repository?.reader else { return }
        let model = HostingAccountsModel(
            title: context.project.name, remotes: { try await reader.remotes() }, service: service,
            tokenStore: tokenStore, settings: settings)
        let controller = HostingAccountsWindowController(model: model, projectWindow: projectWindow) {
            [weak self, weak context] in
            // Адрес ушедшего контекста мог достаться новому: удаляем только свою запись.
            // Запись снимается после выхода из `close()`: контроллер владеет закрывающимся окном.
            Task { @MainActor in
                guard let self, let entry = self.windows[key], entry.context == nil || entry.context === context else {
                    return
                }
                self.windows[key] = nil
            }
        }
        windows[key] = RemotesWindow(context: context, controller: controller)
        controller.present()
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
