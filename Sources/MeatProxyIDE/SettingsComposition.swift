import AppKit
import Core
import UI

/// Окно Settings (одно на приложение) и перезапуск для применения языка (Main).
@MainActor
final class SettingsComposition {
    /// Пользователь выбрал «Restart Now»: после завершения открыть новый экземпляр.
    private(set) var isRestartRequested = false
    private var controller: SettingsWindowController?
    private let pushSettings: PushSettingsModel

    init(pushSettings: PushSettingsModel) {
        self.pushSettings = pushSettings
    }

    var command: Command {
        .settings { [weak self] in self?.show() }
    }

    func show() {
        let controller = controller ?? makeController()
        self.controller = controller
        controller.present()
    }

    /// Завершение отменено (вопрос о несохранённых правках): перезапуска не будет.
    func cancelRestart() {
        isRestartRequested = false
    }

    /// Вызывается из `applicationWillTerminate`, когда состояние окон уже записано: новый экземпляр
    /// читает его при старте. Ждёт ответа LaunchServices, иначе процесс выйдет раньше запуска.
    func relaunchIfRequested() {
        guard isRestartRequested else { return }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        let done = DispatchSemaphore(value: 0)
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: configuration) {
            @Sendable _, error in
            if let error { NSLog("MeatProxyIDE restart failed: %@", String(describing: error)) }
            done.signal()
        }
        _ = done.wait(timeout: .now() + 5)
    }

    private func makeController() -> SettingsWindowController {
        SettingsWindowController(
            appName: AppDelegate.productInfo(from: .main).name,
            model: LanguageSettingsModel(store: UserDefaultsAppLanguageStore()), pushSettings: pushSettings
        ) { [weak self] in
            self?.isRestartRequested = true
            NSApp.terminate(nil)
        }
    }
}

/// `AppleLanguages` домена приложения. Читается именно свой домен: обычный поиск UserDefaults
/// при отсутствии ключа вернул бы системный список языков.
@MainActor
final class UserDefaultsAppLanguageStore: AppLanguageStore {
    static let key = "AppleLanguages"
    private let defaults: UserDefaults
    private let domain: String

    init(
        defaults: UserDefaults = .standard,
        domain: String = Bundle.main.bundleIdentifier ?? "local.meatproxyide.MeatProxyIDE"
    ) {
        self.defaults = defaults
        self.domain = domain
    }

    func loadAppleLanguages() -> [String]? {
        defaults.persistentDomain(forName: domain)?[Self.key] as? [String]
    }

    func saveAppleLanguages(_ languages: [String]?) {
        if let languages {
            defaults.set(languages, forKey: Self.key)
        } else {
            defaults.removeObject(forKey: Self.key)
        }
    }
}
