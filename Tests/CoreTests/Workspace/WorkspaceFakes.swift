import Core

/// Локатор по таблице: папка → корень репозитория.
struct FakeLocator: RepositoryLocator {
    var roots: [String: String]

    func repositoryRoot(containing path: String) async throws(RepositoryLookupFailure) -> ProjectLocation? {
        roots[path].map(ProjectLocation.init(path:))
    }
}

/// Клонер, который «создаёт» репозиторий в таблице локатора через общий ящик.
final class FakeCloner: RepositoryCloner, @unchecked Sendable {
    var failure: CloneFailure?
    private(set) var calls: [(url: String, destination: ProjectLocation)] = []

    func clone(remoteURL: String, into destination: ProjectLocation) async throws(CloneFailure) {
        calls.append((remoteURL, destination))
        if let failure { throw failure }
    }
}

@MainActor
final class InMemoryStore: WorkspaceStore {
    var recent: [ProjectLocation]
    var open: [ProjectLocation]

    init(recent: [ProjectLocation] = [], open: [ProjectLocation] = []) {
        self.recent = recent
        self.open = open
    }

    func loadRecent() -> [ProjectLocation] { recent }
    func saveRecent(_ projects: [ProjectLocation]) { recent = projects }
    func loadOpen() -> [ProjectLocation] { open }
    func saveOpen(_ projects: [ProjectLocation]) { open = projects }
}

@MainActor
final class SpyPresenter: WorkspacePresenter {
    enum Event: Equatable {
        case show(String)
        case showFolder(String)
        case prepareInit(String)
        case replace(String)
        case focus(String)
        case welcome([String])
        case hideWelcome
        case cloneProgress(Bool)
        case error(WorkspaceError)
    }

    private(set) var events: [Event] = []

    var canInitialize = true

    func showProjectWindow(for project: ProjectLocation, hasRepository: Bool) {
        events.append(hasRepository ? .show(project.path) : .showFolder(project.path))
    }
    func prepareToInitializeRepository(for project: ProjectLocation) async -> Bool {
        events.append(.prepareInit(project.path))
        return canInitialize
    }
    func replaceProjectWindow(for project: ProjectLocation) async { events.append(.replace(project.path)) }
    func focusProjectWindow(for project: ProjectLocation) { events.append(.focus(project.path)) }
    func showWelcome(recent: [ProjectLocation]) { events.append(.welcome(recent.map(\.path))) }
    func hideWelcome() { events.append(.hideWelcome) }
    func showCloneProgress(_ inProgress: Bool) { events.append(.cloneProgress(inProgress)) }
    func showError(_ error: WorkspaceError) { events.append(.error(error)) }

    var shownWindows: [String] {
        events.compactMap { if case let .show(path) = $0 { path } else { nil } }
    }
}

func loc(_ path: String) -> ProjectLocation { ProjectLocation(path: path) }

/// Локатор, который задерживает ответ для одного пути до `release()`.
actor GatedLocator: RepositoryLocator {
    private let roots: [String: String]
    private let gatedPath: String
    private var gate: CheckedContinuation<Void, Never>?
    private var arrived: CheckedContinuation<Void, Never>?

    init(roots: [String: String], gatedPath: String) {
        self.roots = roots
        self.gatedPath = gatedPath
    }

    func repositoryRoot(containing path: String) async throws(RepositoryLookupFailure) -> ProjectLocation? {
        if path == gatedPath {
            await withCheckedContinuation { continuation in
                gate = continuation
                arrived?.resume()
                arrived = nil
            }
        }
        return roots[path].map(ProjectLocation.init(path:))
    }

    func waitUntilGated() async {
        if gate != nil { return }
        await withCheckedContinuation { arrived = $0 }
    }

    func release() {
        gate?.resume()
        gate = nil
    }
}

/// Папки на диске по таблице: папка без git → сама папка.
struct FakeFolders: FolderLocator {
    var folders: Set<String>

    func folder(at path: String) async -> ProjectLocation? {
        folders.contains(path) ? ProjectLocation(path: path) : nil
    }
}

/// `git init`: после успеха папка становится репозиторием в таблице локатора.
final class FakeInitializer: RepositoryInitializer, @unchecked Sendable {
    var failure: RepositoryInitFailure?
    private(set) var calls: [ProjectLocation] = []

    func initializeRepository(at project: ProjectLocation) async throws(RepositoryInitFailure) {
        calls.append(project)
        if let failure { throw failure }
    }
}

/// Локатор, где корни меняются по ходу теста (git init).
final class MutableLocator: RepositoryLocator, @unchecked Sendable {
    var roots: [String: String]

    init(roots: [String: String] = [:]) {
        self.roots = roots
    }

    func repositoryRoot(containing path: String) async throws(RepositoryLookupFailure) -> ProjectLocation? {
        roots[path].map(ProjectLocation.init(path:))
    }
}
