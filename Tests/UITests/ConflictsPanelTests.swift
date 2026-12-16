import AppKit
import Core
import SwiftUI
import Testing
@testable import UI

private actor ConflictPanelGitState {
    var operation: InProgressOperation = .none
    var entries: [StatusEntry] = []
    var controls: [OperationControl] = []

    func stopOnConflict() {
        operation = .rebase
        entries = [StatusEntry(path: "a.txt", kind: .conflicted(.bothModified))]
    }

    func control(_ action: OperationControl) {
        controls.append(action)
        operation = .none
        entries = []
    }
}

/// git окна: rebase, остановленный на конфликте (или без операции до `stopOnConflict`).
private struct ConflictPanelGit: GitClient {
    let state = ConflictPanelGitState()

    func status() async throws -> WorkingTreeStatus {
        WorkingTreeStatus(branch: BranchStatus(head: ObjectID("h"), name: nil), entries: await state.entries)
    }
    func inProgressOperation() async throws -> InProgressOperation { await state.operation }
    func diff(_ target: DiffTarget, paths: [RepoPath], contextLines: Int) async throws -> [FileDiff] { [] }
    func content(of path: RepoPath, at version: FileVersion) async throws -> [UInt8] { [] }
    func log(_ query: LogQuery) async throws -> [Commit] { [] }
    func refs() async throws -> [Ref] { [] }
    func remotes() async throws -> [Remote] { [] }
    func stage(_ paths: [RepoPath]) async throws {}
    func unstage(_ paths: [RepoPath]) async throws {}
    func applyToIndex(_ patch: IndexPatch) async throws {}
    func discardWorkingTreeChanges(_ paths: [RepoPath]) async throws {}
    func commit(message: String, options: CommitOptions) async throws -> ObjectID { ObjectID("0") }
    func commit(_ changes: CommitChangeSet, message: String, options: CommitOptions) async throws -> ObjectID { ObjectID("0") }
    func fetch(_ options: FetchOptions) async throws {}
    func pull(_ options: PullOptions) async throws {}
    func push(_ options: PushOptions) async throws {}
    func checkout(_ target: CheckoutTarget) async throws {}
    func createBranch(_ name: String, startPoint: String?) async throws {}
    func deleteBranch(_ name: String, force: Bool) async throws {}
    func merge(_ revision: String, options: MergeOptions) async throws {}
    func rebase(onto revision: String) async throws {}
    func control(_ operation: InProgressOperation, _ action: OperationControl) async throws { await state.control(action) }
    func cherryPick(_ commit: ObjectID, mainline: Int?) async throws {}
    func revert(_ commit: ObjectID, mainline: Int?) async throws {}
}

@MainActor
@Suite(.serialized) struct ConflictsPanelTests {
    private func settle() async {
        for _ in 0..<30 { await Task.yield() }
    }

    private func makeWindow(
        git: ConflictPanelGit, panels: [PanelDescriptor] = [.conflictsPanel(agentCommand: { "my-agent" })]
    ) -> MainWindowController {
        let environment = ProjectWindowEnvironment(
            panels: PanelRegistry.standard.registering(panels), layoutStore: MemoryLayoutStore()
        ) { project in
            Repository(root: RepositoryRoot(path: project.path), git: git)
        }
        let controller = MainWindowController(project: ProjectLocation(path: "/tmp/meatproxyide-conflicts"), environment: environment)
        controller.window?.setFrameAutosaveName("")
        return controller
    }

    private func panel(in controller: MainWindowController) -> ConflictsPanelView? {
        controller.window?.contentView?.descendants(of: ConflictsPanelView.self).first
    }

    @Test func panelOpensItselfWhenTheOperationStopsOnConflicts() async {
        let git = ConflictPanelGit()
        let controller = makeWindow(git: git)
        await controller.context.repository?.refresh()
        await settle()
        #expect(!controller.context.layout.isShowing(.conflicts))

        await git.state.stopOnConflict()
        await controller.context.repository?.refresh()
        await settle()
        #expect(controller.context.layout.isShowing(.conflicts))
        controller.close()
    }

    @Test func resolveConflictsCommandIsEnabledOnlyDuringAnOperation() async {
        let git = ConflictPanelGit()
        let controller = makeWindow(git: git)
        let registry = CommandRegistry.standard.registering([Command.conflictsResolve])
        #expect(registry.catalog(keymap: .jetBrainsMacOS).issues.isEmpty)
        let commands = CommandController(registry: registry, keymap: .jetBrainsMacOS) {
            CommandContext(windows: nil, projectWindow: controller)
        }
        await controller.context.repository?.refresh()
        #expect(!commands.isEnabled(.conflictsResolve))

        await git.state.stopOnConflict()
        await controller.context.repository?.refresh()
        controller.context.layout.showPanel(.project)
        #expect(commands.isEnabled(.conflictsResolve))
        #expect(commands.perform(.conflictsResolve))
        #expect(controller.context.layout.isShowing(.conflicts))
        controller.close()
    }

    @Test func panelShowsTheConflictAndContinuesTheRebase() async throws {
        let git = ConflictPanelGit()
        await git.state.stopOnConflict()
        let controller = makeWindow(git: git)
        await controller.context.repository?.refresh()
        await settle()
        controller.window?.layoutIfNeeded()
        let view = try #require(panel(in: controller))
        #expect(view.model.files.map(\.path) == ["a.txt"])
        #expect(!view.model.canContinue)
        #expect(view.descendants(of: NSView.self).contains { String(describing: type(of: $0)).contains("NSHostingView") })

        // Копирование промпта — в свой буфер обмена, общий не трогается.
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("meatproxyide-conflicts-\(UUID().uuidString)"))
        view.pasteboard = pasteboard
        view.copyPrompt()
        #expect(pasteboard.string(forType: .string)?.contains("- a.txt (both modified)") == true)
        #expect(view.agentNotice.text == "Prompt copied. Paste it into your agent.")
        pasteboard.releaseGlobally()

        await view.model.control(.abort)
        #expect(await git.state.controls == [.abort])
        #expect(view.model.operation == .none)
        controller.close()
    }

    @Test func askAgentRunsTheAgentInANewTerminalTab() async throws {
        let git = ConflictPanelGit()
        await git.state.stopOnConflict()
        let launch = TerminalLaunch(
            executable: "/bin/sh", argv0: "-sh", arguments: [], environment: [:], currentDirectory: "/")
        let terminalPanel = PanelDescriptor(id: .terminal, title: "Terminal", zone: .bottom, order: 100, symbol: "apple.terminal") { _ in
            TerminalPanelView(launch: launch, startsProcesses: false)
        }
        let controller = makeWindow(git: git, panels: [.conflictsPanel(agentCommand: { "my-agent" }), terminalPanel])
        await controller.context.repository?.refresh()
        await settle()
        controller.window?.layoutIfNeeded()
        let view = try #require(panel(in: controller))

        view.runAgentInTerminal()
        #expect(controller.context.layout.isShowing(.terminal))
        // Терминал появляется в окне при обновлении раскладки, команда уходит следующим шагом.
        for _ in 0..<50 where view.agentNotice.text == nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        let terminal = try #require(controller.window?.contentView.flatMap(TerminalPanelView.find(in:)))
        #expect(terminal.tabs.tabs.count == 2)
        let command = try #require(terminal.lastRunCommand)
        #expect(command.hasPrefix("my-agent \"$(cat '"))
        #expect(command.utf8.count < 1024)
        let path = String(command.dropFirst("my-agent \"$(cat '".count).dropLast("')\"".count))
        #expect(try String(contentsOfFile: path, encoding: .utf8).hasPrefix("Resolve the Git rebase conflicts"))
        try? FileManager.default.removeItem(atPath: path)
        #expect(view.agentNotice.text == "Started my-agent in the terminal.")
        controller.close()
    }

    @Test func askAgentWithoutTerminalCopiesThePrompt() async throws {
        let git = ConflictPanelGit()
        await git.state.stopOnConflict()
        let registry = PanelRegistry().registering([.conflictsPanel(agentCommand: { "" })])
        let environment = ProjectWindowEnvironment(panels: registry, layoutStore: MemoryLayoutStore()) { project in
            Repository(root: RepositoryRoot(path: project.path), git: git)
        }
        let controller = MainWindowController(project: ProjectLocation(path: "/tmp/meatproxyide-conflicts-2"), environment: environment)
        controller.window?.setFrameAutosaveName("")
        await controller.context.repository?.refresh()
        await settle()
        controller.window?.layoutIfNeeded()
        let view = try #require(panel(in: controller))
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("meatproxyide-conflicts-\(UUID().uuidString)"))
        view.pasteboard = pasteboard

        view.runAgentInTerminal()
        #expect(pasteboard.string(forType: .string)?.hasPrefix("Resolve the Git rebase conflicts") == true)
        #expect(view.agentNotice.text == "No terminal panel: the prompt is copied instead.")
        pasteboard.releaseGlobally()
        controller.close()
    }

    @Test func agentCommandReadsThePromptFromAQuotedFile() throws {
        let file = URL(fileURLWithPath: "/tmp/it's here/p.md")
        #expect(AgentShellCommand.line(agent: "claude --model x", promptFile: file) == #"claude --model x "$(cat '/tmp/it'\''s here/p.md')""#)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("meatproxyide-tests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let long = String(repeating: "файл/путь ", count: 500)
        let written = try AgentShellCommand.writePrompt(long, directory: directory)
        #expect(try String(contentsOf: written, encoding: .utf8) == long)
        #expect(AgentShellCommand.line(agent: "claude", promptFile: written).utf8.count < 300)
    }

    @Test func terminalRunOpensATabAndRemembersTheCommand() {
        let launch = TerminalLaunch(executable: "/bin/sh", argv0: "-sh", arguments: [], environment: [:], currentDirectory: "/")
        let terminal = TerminalPanelView(launch: launch, startsProcesses: false)
        #expect(terminal.tabs.tabs.count == 1)
        terminal.run("echo hi")
        #expect(terminal.tabs.tabs.count == 2)
        #expect(terminal.tabs.selectedID == terminal.tabs.tabs.last?.id)
        #expect(terminal.lastRunCommand == "echo hi")
    }
}

extension NSView {
    fileprivate func descendants<T: NSView>(of type: T.Type) -> [T] {
        subviews.flatMap { (($0 as? T).map { [$0] } ?? []) + $0.descendants(of: type) }
    }
}
