import Foundation

/// Вариант использования «рабочее пространство»: какие проекты открыты, по окну на каждый,
/// что показывает Welcome, что восстанавливается при запуске.
///
/// Правила:
/// - проект — корень git-репозитория (папка внутри репозитория открывает его корень)
///   либо папка без git, которая открывается как есть, без репозитория;
/// - один проект — одно окно: повторное открытие фокусирует уже открытое;
/// - Welcome виден, когда не открыт ни один проект;
/// - недавние и открытые проекты переживают перезапуск (через `WorkspaceStore`);
/// - окна, закрытые выходом из приложения, восстанавливаются при следующем запуске;
/// - пока идёт хотя бы одно клонирование, presenter показывает индикатор.
@MainActor
public final class Workspace {
    private let locator: any RepositoryLocator
    private let folders: any FolderLocator
    private let initializer: any RepositoryInitializer
    private let cloner: any RepositoryCloner
    private let store: any WorkspaceStore
    private weak var presenter: (any WorkspacePresenter)?

    public private(set) var recent: RecentProjects
    public private(set) var openProjects: [ProjectLocation] = []
    private var isTerminating = false
    private var isRestoring = false
    private var activeClones = 0
    private var initializing: Set<ProjectLocation> = []

    public init(
        locator: any RepositoryLocator,
        folders: any FolderLocator,
        initializer: any RepositoryInitializer,
        cloner: any RepositoryCloner,
        store: any WorkspaceStore,
        presenter: any WorkspacePresenter
    ) {
        self.locator = locator
        self.folders = folders
        self.initializer = initializer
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
            let resolved: Resolved?
            do {
                resolved = try await resolve(saved.path)
            } catch {
                presenter?.showError(.repositoryLookupFailed(path: saved.path, message: error.message))
                continue
            }
            guard let project = resolved else { continue }
            activate(project.location, hasRepository: project.hasRepository, rememberInRecent: false)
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
        let resolved: Resolved?
        do {
            resolved = try await resolve(path)
        } catch {
            presenter?.showError(.repositoryLookupFailed(path: path, message: error.message))
            return
        }
        guard let project = resolved else {
            let missing = ProjectLocation(path: path)
            if recent.items.contains(missing) {
                recent.remove(missing)
                store.saveRecent(recent.items)
                refreshWelcomeIfVisible()
            }
            presenter?.showError(.folderNotFound(path: path))
            return
        }
        activate(project.location, hasRepository: project.hasRepository, rememberInRecent: true)
    }

    /// Git ▸ Initialize Git Repository: `git init` в папке открытого проекта без git,
    /// после успеха окно заменяется окном с репозиторием.
    public func initializeRepository(in project: ProjectLocation) async {
        guard openProjects.contains(project), !initializing.contains(project) else { return }
        initializing.insert(project)
        defer { initializing.remove(project) }
        guard await presenter?.prepareToInitializeRepository(for: project) == true else { return }
        // Репозиторий мог появиться после открытия окна (git init в терминале): создавать нечего.
        do {
            if try await locator.repositoryRoot(containing: project.path) != project {
                do {
                    try await initializer.initializeRepository(at: project)
                } catch {
                    presenter?.showError(.initFailed(path: project.path, message: error.message))
                    return
                }
                guard try await locator.repositoryRoot(containing: project.path) == project else {
                    presenter?.showError(.initFailed(path: project.path, message: String(localized: "git does not see a repository in this folder", table: "Core", comment: "Error after git init")))
                    return
                }
            }
        } catch {
            presenter?.showError(.repositoryLookupFailed(path: project.path, message: error.message))
            return
        }
        guard openProjects.contains(project) else { return }
        await presenter?.replaceProjectWindow(for: project)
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

    private typealias Resolved = (location: ProjectLocation, hasRepository: Bool)

    /// Корень репозитория, содержащего `path`; нет репозитория — сама папка без git.
    private func resolve(_ path: String) async throws(RepositoryLookupFailure) -> Resolved? {
        if let root = try await locator.repositoryRoot(containing: path) { return (root, true) }
        if let folder = await folders.folder(at: path) { return (folder, false) }
        return nil
    }

    private func activate(_ project: ProjectLocation, hasRepository: Bool, rememberInRecent: Bool) {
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
        presenter?.showProjectWindow(for: project, hasRepository: hasRepository)
        presenter?.hideWelcome()
    }

    private func refreshWelcomeIfVisible() {
        if openProjects.isEmpty {
            presenter?.showWelcome(recent: recent.items)
        }
    }
}
