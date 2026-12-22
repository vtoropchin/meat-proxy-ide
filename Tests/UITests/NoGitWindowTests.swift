import AppKit
import Core
import Testing
@testable import UI

private struct FolderFiles: TextFileAccess {
    func read(_ path: RepoPath, maxBytes: Int) async throws(EditorFileError) -> FileReadResult {
        .content(Array(path.rawValue.utf8))
    }

    func write(_ bytes: [UInt8], to path: RepoPath) async throws(EditorFileError) {}
}

/// Окно папки без git: панели и команды git, переход в режим git после Initialize.
@MainActor
@Suite(.serialized) struct NoGitWindowTests {
    private let project = ProjectLocation(path: "/tmp/meatproxyide-no-git-test")

    private func environment(repositories: @escaping @MainActor () -> Void = {}) -> ProjectWindowEnvironment {
        ProjectWindowEnvironment(
            panels: .standard, layoutStore: MemoryLayoutStore(),
            makeRepository: { project in
                repositories()
                return Repository(root: RepositoryRoot(path: project.path), git: StubGit())
            },
            makeEditor: { _, repository in EditorSession(files: FolderFiles(), baseline: repository?.reader) })
    }

    private func makeWindow(hasRepository: Bool) -> MainWindowController {
        MainWindowController(project: project, hasRepository: hasRepository, environment: environment())
    }

    private func commands(_ window: MainWindowController, _ registry: CommandRegistry) -> CommandController {
        CommandController(registry: registry, keymap: .jetBrainsMacOS) {
            CommandContext(windows: nil, projectWindow: window, keyWindow: window.window)
        }
    }

    @Test func windowWithoutRepositoryCreatesNoRepository() {
        var created = 0
        let window = MainWindowController(
            project: project, hasRepository: false, environment: environment { created += 1 })
        defer { window.close() }
        #expect(created == 0)
        #expect(window.context.repository == nil)
        #expect(window.context.branches == nil)
        #expect(window.context.root.path == project.path)
    }

    @Test func panelsRequiringRepositoryAreUnavailable() {
        let registry = PanelRegistry.standard.available(hasRepository: false)
        #expect(registry.descriptor(for: .commit) == nil)
        #expect(registry.descriptor(for: .gitLog) == nil)
        #expect(registry.descriptor(for: .project) != nil)
        #expect(registry.descriptor(for: .terminal) != nil)

        let withGit = PanelRegistry.standard.available(hasRepository: true)
        #expect(withGit.descriptor(for: .commit) != nil)
        #expect(withGit.descriptor(for: .gitLog) != nil)
    }

    @Test func gitPanelDescriptorsRequireRepository() {
        #expect(PanelDescriptor.conflictsPanel(agentCommand: { "claude" }).requiresRepository)
        #expect(PanelDescriptor.pullRequestsPanel { _, _ in fatalError() }.requiresRepository)
    }

    @Test func gitCommandsAreDisabledWithoutRepository() {
        let window = makeWindow(hasRepository: false)
        defer { window.close() }
        var registry = CommandRegistry.standard
        registry.register(Command.branchSyncCommands)
        registry.register(Command.conflictsResolve)
        registry.register(Command.changeCommands)
        registry.register(Command.createPullRequest { _ in fatalError() })
        let controller = commands(window, registry)
        for id: CommandID in [.branchesFetch, .conflictsResolve, .createPullRequest] {
            #expect(!controller.isEnabled(id), "\(id.rawValue)")
        }
        for command in Command.branchSyncCommands {
            #expect(!controller.isEnabled(command.id), "\(command.id.rawValue)")
        }
    }

    @Test func initializeIsEnabledOnlyWithoutRepository() {
        var registry = CommandRegistry.standard
        var ran = 0
        registry.register(Command.initializeRepository { _, _ in ran += 1 })

        let folder = makeWindow(hasRepository: false)
        defer { folder.close() }
        #expect(commands(folder, registry).perform(.initializeRepository))
        #expect(ran == 1)

        let git = makeWindow(hasRepository: true)
        defer { git.close() }
        #expect(!commands(git, registry).isEnabled(.initializeRepository))

        let none = CommandController(registry: registry, keymap: .jetBrainsMacOS) {
            CommandContext(windows: nil, projectWindow: nil, keyWindow: nil)
        }
        #expect(!none.isEnabled(.initializeRepository))
    }

    @Test func replacingWindowAfterInitKeepsTabsAndSelection() async throws {
        let manager = WindowManager(
            product: ProductInfo(name: "Test", version: "0"), projectEnvironment: environment())
        manager.showProjectWindow(for: project, hasRepository: false)
        let folder = try #require(manager.projectWindow(for: project))
        await folder.context.editor.open("a.txt")
        await folder.context.editor.open("b.txt")
        folder.context.editor.select("a.txt")

        #expect(await manager.prepareToInitializeRepository(for: project))
        await manager.replaceProjectWindow(for: project)

        let git = try #require(manager.projectWindow(for: project))
        defer { git.close() }
        #expect(git !== folder)
        #expect(git.context.repository != nil)
        #expect(git.context.editor.documents.map(\.path) == ["a.txt", "b.txt"])
        #expect(git.context.editor.selectedPath == "a.txt")
        #expect(manager.openProjectCount == 1)
    }

    @Test func prepareFailsWhenProjectWindowIsNotOpen() async {
        let manager = WindowManager(
            product: ProductInfo(name: "Test", version: "0"), projectEnvironment: environment())
        #expect(await manager.prepareToInitializeRepository(for: project) == false)
    }

    @Test func dropAcceptsOnlyFolders() {
        let manager = WindowManager(
            product: ProductInfo(name: "Test", version: "0"), projectEnvironment: environment())
        #expect(!manager.openFolders([URL(fileURLWithPath: "/tmp/file.txt", isDirectory: false)]))
        #expect(!manager.openFolders([URL(string: "https://example.com/")!]))
        #expect(manager.openFolders([URL(fileURLWithPath: "/tmp/some-folder", isDirectory: true)]))
    }
}
