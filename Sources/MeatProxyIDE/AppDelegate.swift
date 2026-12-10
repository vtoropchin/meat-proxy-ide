import AppKit
import Core
import Git
import UI

/// Main: composition root. Единственное место, где встречаются конкретные модули
/// (UI и адаптеры вроде Git подключаются здесь, когда появятся их порты в Core).
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var mainWindowController: MainWindowController?
    private let hosting: HostingComposition = {
        let environment = GitEnvironment.loginShell()
        return HostingComposition(git: GitCLI(environment: environment), environment: environment)
    }()

    func applicationDidFinishLaunching(_ notification: Notification) {
        let controller = MainWindowController(product: Self.productInfo(from: .main))
        controller.showWindow(nil)
        mainWindowController = controller
        hosting.installMenuItem()
        NSApp.activate()
    }

    /// Имя и версия берутся из Info.plist бандла — единственного источника версии.
    static func productInfo(from bundle: Bundle) -> ProductInfo {
        let info = bundle.infoDictionary ?? [:]
        let name = info["CFBundleName"] as? String ?? "MeatProxyIDE"
        let version = info["CFBundleShortVersionString"] as? String ?? "dev"
        return ProductInfo(name: name, version: version)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }
}
