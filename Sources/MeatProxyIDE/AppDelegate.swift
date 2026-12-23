import AppKit
import Core
import Diagrams
import FileSystem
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
    private var appName = "MeatProxyIDE"
    /// «Don't ask again» в подтверждении выхода (ключ `app.confirmQuit`: `false` — не спрашивать).
    static let confirmQuitKey = "app.confirmQuit"
    private let hosting: HostingComposition = {
        let environment = GitEnvironment.loginShell()
        return HostingComposition(environment: environment)
    }()
    private lazy var pullRequests = PullRequestComposition(hosting: hosting)
    /// Защищённые ветки и выбор тегов push: одна модель на окна Push и Settings ▸ Git.
    private let pushSettings = PushSettingsModel(store: UserDefaultsPushSettingsStore())
    private lazy var settings = SettingsComposition(pushSettings: pushSettings)
    /// Смоук-замер бюджета (только при `MEATPROXY_SMOKE_PROJECT`, см. `BudgetSmoke`).
    private let smoke: BudgetSmoke? = BudgetSmoke.Configuration(environment: ProcessInfo.processInfo.environment)
        .map { BudgetSmoke(configuration: $0) }

    func applicationDidFinishLaunching(_ notification: Notification) {
        smoke?.didFinishLaunching()
        let product = Self.productInfo(from: .main)
        appName = product.name
        // Окружение login-оболочки: PATH для хуков, LFS и credential helper при запуске из Dock.
        // Сетевые команды по https без credential helper получают токен хостинга (gh → glab →
        // Keychain) через GIT_ASKPASS.
        let git = GitCLI(environment: .app, credentials: hosting.service)
        // Подсветка синтаксиса: у редактора и diff-вьюеров свои экземпляры (свой кэш деревьев и
        // своя очередь), чтобы разбор сторон большого диффа не задерживал подсветку правки.
        // Бюджет памяти (docs/budget.md): дерево tree-sitter занимает до ~50 байт на знак плотного
        // кода. Кэш деревьев редактора ограничен объёмом текста; диффы только смотрят (правки
        // нет, инкрементальный разбор не нужен) и деревьев не хранят.
        let syntax = TreeSitterHighlighter(cacheBudget: Self.syntaxCacheBudget)
        DiffViewerController.defaultHighlighter = TreeSitterHighlighter(cacheLimit: 0)
        var projectEnvironment = ProjectWindowEnvironment(
            panels: ProjectPanels.registry(ProjectPanels.Dependencies(pullRequests: pullRequests)),
            layoutStore: UserDefaultsWindowLayoutStore(),
            fileWatching: LiveFileWatchingFactory(environment: .app),
            makeRepository: { project in
                let root = RepositoryRoot(path: project.path)
                return Repository(root: root, git: git.client(for: root))
            },
            makeEditor: { root, repository in
                EditorSession(
                    files: DiskTextFileStore(root: root), baseline: repository?.reader, highlighter: syntax)
            }
        )
        // Режим Markdown-вкладок общий для всех окон и переживает перезапуск.
        projectEnvironment.markdownViewMode = MarkdownViewModeModel(store: UserDefaultsMarkdownViewModeStore())
        projectEnvironment.commitFileListMode = CommitFileListViewModeModel(store: UserDefaultsCommitFileListViewModeStore())
        projectEnvironment.commitMessageHistory = UserDefaultsCommitMessageHistoryStore()
        // Схемы mermaid: web view создаётся при первой схеме, mermaid.js кладёт `make app`.
        projectEnvironment.diagrams = DiagramLibrary(
            renderer: MermaidRenderer(scriptURL: Bundle.main.url(forResource: "mermaid.min", withExtension: "js")))
        projectEnvironment.pushSettings = pushSettings
        let webBrowsers = WorkspaceWebBrowsers()
        projectEnvironment.webBrowsers = webBrowsers
        projectEnvironment.fileOperating = DiskFileOperations()
        projectEnvironment.makeSymbolIndex = SymbolIndexComposition.makeFactory(
            bundleIdentifier: Bundle.main.bundleIdentifier ?? "local.meatproxyide.MeatProxyIDE", environment: .app)
        let windows = WindowManager(product: product, projectEnvironment: projectEnvironment)
        let workspace = Workspace(
            locator: GitRepositoryLocator(cli: git),
            folders: DiskFolderLocator(),
            initializer: GitRepositoryInitializer(cli: git),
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
                    hosting: hosting, pullRequests: pullRequests, settings: settings,
                    fileSearch: FileSearchComposition.makeController(),
                    browsers: OpenInBrowser(browsers: webBrowsers).installedBrowsers)),
            keymap: .jetBrainsMacOS,
            context: { [weak windows] in CommandContext(windows: windows, projectWindow: windows?.keyProjectWindow) })
        commands.install(appName: product.name)
        self.commands = commands
        windowManager = windows
        self.workspace = workspace
        NSApp.activate()
        let requested = pendingOpenPaths
        pendingOpenPaths = []
        Task {
            await workspace.start()
            for path in requested { await workspace.open(path: path) }
        }
    }

    /// Папки из Finder, Dock и `open -a` (в том числе пришедшие до конца запуска).
    private var pendingOpenPaths: [String] = []

    func application(_ application: NSApplication, open urls: [URL]) {
        let paths = urls.filter(\.isFileURL).map(\.path)
        guard let workspace else {
            pendingOpenPaths += paths
            return
        }
        Task { for path in paths { await workspace.open(path: path) } }
    }

    /// ⌘Q: несохранённые правки — только их вопрос; иначе при открытых проектах — подтверждение
    /// (его можно отключить); решение — `QuitPolicy` (Core).
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let windowManager else { return .terminateNow }
        let defaults = UserDefaults.standard
        let decision = QuitPolicy.decide(
            hasUnsavedChanges: windowManager.hasUnsavedChanges,
            openProjects: windowManager.openProjectCount,
            // Смоук-замер завершает приложение сам: диалог его бы остановил. Перезапуск из Settings
            // пользователь уже подтвердил.
            confirmationSuppressed: smoke != nil || settings.isRestartRequested
                || !(defaults.object(forKey: Self.confirmQuitKey) as? Bool ?? true))
        switch decision {
        case .quit:
            return .terminateNow
        case .askUnsaved:
            windowManager.confirmTermination { [settings] proceed in
                if !proceed { settings.cancelRestart() }
                NSApp.reply(toApplicationShouldTerminate: proceed)
            }
            return .terminateLater
        case .confirm(let projects):
            let answer = QuitConfirmation.ask(appName: appName, projects: projects)
            if answer.shouldQuit, answer.suppressFutureAsks {
                defaults.set(false, forKey: Self.confirmQuitKey)
            }
            return answer.shouldQuit ? .terminateNow : .terminateCancel
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        workspace?.prepareForTermination()
        settings.relaunchIfRequested()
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

    /// Закрытие последнего окна проекта показывает Welcome, закрытие Welcome оставляет
    /// приложение в Dock (возврат — Welcome по щелчку); выход — ⌘Q.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }
}
