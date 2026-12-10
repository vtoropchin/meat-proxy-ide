import AppKit
import Core
import Git
import Syntax
import UI

/// Main: composition root. Единственное место, где встречаются конкретные модули:
/// git-адаптеры и хранилище подключаются к варианту использования `Workspace`, окна — из UI.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var windowManager: WindowManager?
    private var workspace: Workspace?
    private var commands: CommandController?
    private let hosting: HostingComposition = {
        let environment = GitEnvironment.loginShell()
        return HostingComposition(git: GitCLI(environment: environment), environment: environment)
    }()
    private lazy var pullRequests = PullRequestComposition(hosting: hosting)
    /// Смоук-замер бюджета (только при `MEATPROXY_SMOKE_PROJECT`, см. `BudgetSmoke`).
    private let smoke: BudgetSmoke? = BudgetSmoke.Configuration(environment: ProcessInfo.processInfo.environment)
        .map { BudgetSmoke(configuration: $0) }

    func applicationDidFinishLaunching(_ notification: Notification) {
        smoke?.didFinishLaunching()
        let product = Self.productInfo(from: .main)
        // Окружение login-оболочки: PATH для хуков, LFS и credential helper при запуске из Dock.
        let git = GitCLI(environment: .app)
        // Подсветка синтаксиса: у редактора и diff-вьюеров свои экземпляры (свой кэш деревьев и
        // своя очередь), чтобы разбор сторон большого диффа не задерживал подсветку правки.
        // Бюджет памяти (docs/budget.md): дерево tree-sitter занимает до ~50 байт на знак плотного
        // кода. Кэш деревьев редактора ограничен объёмом текста; диффы только смотрят (правки
        // нет, инкрементальный разбор не нужен) и деревьев не хранят.
        let syntax = TreeSitterHighlighter(cacheBudget: Self.syntaxCacheBudget)
        DiffViewerController.defaultHighlighter = TreeSitterHighlighter(cacheLimit: 0)
        let windows = WindowManager(
            product: product,
            projectEnvironment: ProjectWindowEnvironment(
                panels: ProjectPanels.registry(ProjectPanels.Dependencies(pullRequests: pullRequests)),
                layoutStore: UserDefaultsWindowLayoutStore(),
                fileWatching: LiveFileWatchingFactory(environment: .app),
                makeRepository: { project in
                    let root = RepositoryRoot(path: project.path)
                    return Repository(root: root, git: git.client(for: root))
                },
                makeEditor: { repository in
                    EditorSession(
                        files: DiskTextFileStore(root: repository.root), baseline: repository.reader, highlighter: syntax)
                }
            )
        )
        let workspace = Workspace(
            locator: GitRepositoryLocator(cli: git),
            cloner: GitRepositoryCloner(cli: git),
            store: UserDefaultsWorkspaceStore(),
            presenter: windows
        )
        windows.attach(workspace)
        if let smoke {
            windows.onProjectWindowShown = { smoke.projectWindowShown($0) }
        }
        let commands = CommandController(
            registry: AppCommands.registry(
                AppCommands.Dependencies(
                    hosting: hosting, pullRequests: pullRequests, fileSearch: FileSearchComposition.makeController())),
            keymap: .jetBrainsMacOS,
            context: { [weak windows] in CommandContext(windows: windows, projectWindow: windows?.keyProjectWindow) })
        commands.install(appName: product.name)
        self.commands = commands
        windowManager = windows
        self.workspace = workspace
        NSApp.activate()
        Task { await workspace.start() }
    }

    /// ⌘Q при несохранённых правках в редакторе: спросить, сохранить ли их, до выхода.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let windowManager, windowManager.hasUnsavedChanges else { return .terminateNow }
        windowManager.confirmTermination { proceed in
            NSApp.reply(toApplicationShouldTerminate: proceed)
        }
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) {
        workspace?.prepareForTermination()
    }

    /// Суммарная длина (UTF-16) текстов, чьи деревья разбора держит подсветка редактора
    /// (≈ 12 МБ на плотном коде; самый свежий файл держится всегда).
    static let syntaxCacheBudget = 250_000

    /// Имя и версия берутся из Info.plist бандла — единственного источника версии.
    static func productInfo(from bundle: Bundle) -> ProductInfo {
        let info = bundle.infoDictionary ?? [:]
        let name = info["CFBundleName"] as? String ?? "MeatProxyIDE"
        let version = info["CFBundleShortVersionString"] as? String ?? "dev"
        return ProductInfo(name: name, version: version)
    }

    /// Щелчок по иконке в Dock без видимых окон возвращает Welcome.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            workspace?.showWelcome()
        }
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }
}
