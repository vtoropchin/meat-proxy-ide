/// Вариант использования «рабочее пространство»: какие проекты открыты, по окну на каждый,
/// что показывает Welcome, что восстанавливается при запуске.
///
/// Правила:
/// - проект — корень git-репозитория; папка внутри репозитория открывает его корень;
/// - один проект — одно окно: повторное открытие фокусирует уже открытое;
/// - Welcome виден, когда не открыт ни один проект;
/// - недавние и открытые проекты переживают перезапуск (через `WorkspaceStore`);
/// - окна, закрытые выходом из приложения, восстанавливаются при следующем запуске;
/// - пока идёт хотя бы одно клонирование, presenter показывает индикатор.
@MainActor
public final class Workspace {
    private let locator: any RepositoryLocator
    private let cloner: any RepositoryCloner
    private let store: any WorkspaceStore
    private weak var presenter: (any WorkspacePresenter)?

    public private(set) var recent: RecentProjects
    public private(set) var openProjects: [ProjectLocation] = []
    private var isTerminating = false
    private var isRestoring = false
    private var activeClones = 0

    public init(
        locator: any RepositoryLocator,
        cloner: any RepositoryCloner,
        store: any WorkspaceStore,
        presenter: any WorkspacePresenter
    ) {
        self.locator = locator
        self.cloner = cloner
        self.store = store
        self.presenter = presenter
        self.recent = RecentProjects(store.loadRecent())
    }

    /// Запуск приложения: восстановить окна прошлого сеанса либо показать Welcome.
    public func start() async {
        // Пока список не восстановлен целиком, сохранённый набор не перезаписывается:
        // выход посреди восстановления не должен терять ещё не открытые проекты.
        isRestoring = true
        for saved in store.loadOpen() {
            guard let root = await locator.repositoryRoot(containing: saved.path) else { continue }
            activate(root, rememberInRecent: false)
        }
        isRestoring = false
        guard !isTerminating else { return }
        store.saveOpen(openProjects)
        if openProjects.isEmpty {
            presenter?.showWelcome(recent: recent.items)
        }
    }

    /// Открыть папку (из диалога или списка недавних).
    public func open(path: String) async {
        guard let root = await locator.repositoryRoot(containing: path) else {
            let missing = ProjectLocation(path: path)
            if recent.items.contains(missing) {
                recent.remove(missing)
                store.saveRecent(recent.items)
                refreshWelcomeIfVisible()
            }
            presenter?.showError(.notARepository(path: path))
            return
        }
        activate(root, rememberInRecent: true)
    }

    /// Клонировать репозиторий и открыть клон.
    public func clone(_ request: CloneRequest) async {
        guard let destination = request.destination else {
            presenter?.showError(.invalidCloneURL(request.remoteURL))
            return
        }
        activeClones += 1
        if activeClones == 1 {
            presenter?.showCloneProgress(true)
        }
        let result: Result<Void, CloneFailure>
        do {
            try await cloner.clone(remoteURL: request.remoteURL, into: destination)
            result = .success(())
        } catch {
            result = .failure(error)
        }
        activeClones -= 1
        if activeClones == 0 {
            presenter?.showCloneProgress(false)
        }
        switch result {
        case .success:
            await open(path: destination.path)
        case let .failure(error):
            presenter?.showError(.cloneFailed(url: request.remoteURL, message: error.message))
        }
    }

    /// Пользователь закрыл окно проекта.
    public func projectWindowClosed(_ project: ProjectLocation) {
        // Выход из приложения закрывает окна, но не «закрывает проекты»: их восстановит запуск.
        guard !isTerminating else { return }
        guard openProjects.contains(project) else { return }
        openProjects.removeAll { $0 == project }
        store.saveOpen(openProjects)
        if openProjects.isEmpty {
            presenter?.showWelcome(recent: recent.items)
        }
    }

    public func removeFromRecent(_ project: ProjectLocation) {
        recent.remove(project)
        store.saveRecent(recent.items)
        refreshWelcomeIfVisible()
    }

    /// Показать Welcome по команде меню, даже при открытых проектах.
    public func showWelcome() {
        presenter?.showWelcome(recent: recent.items)
    }

    /// Приложение завершается: текущий набор открытых проектов фиксируется для восстановления.
    public func prepareForTermination() {
        isTerminating = true
        if !isRestoring {
            store.saveOpen(openProjects)
        }
    }

    private func activate(_ project: ProjectLocation, rememberInRecent: Bool) {
        if rememberInRecent {
            recent.touch(project)
            store.saveRecent(recent.items)
        }
        if openProjects.contains(project) {
            presenter?.focusProjectWindow(for: project)
            return
        }
        openProjects.append(project)
        if !isRestoring {
            store.saveOpen(openProjects)
        }
        presenter?.showProjectWindow(for: project)
        presenter?.hideWelcome()
    }

    private func refreshWelcomeIfVisible() {
        if openProjects.isEmpty {
            presenter?.showWelcome(recent: recent.items)
        }
    }
}
