import AppKit
import Core

/// Окно диффа панели коммита: файл рабочего дерева против HEAD с флажками блоков.
/// Флажки — тот же выбор, что у панели: снятые блоки не войдут в коммит.
@MainActor
final class CommitDiffWindowController: NSWindowController, NSWindowDelegate {
    private let workflow: CommitWorkflow
    let viewer: DiffViewerController
    private var head: ObjectID?

    init(
        workflow: CommitWorkflow, sourceJump: DiffSourceJumpAction? = nil, fileNavigation: DiffFileNavigation? = nil
    ) {
        self.workflow = workflow
        viewer = DiffViewerController(reader: workflow.repository.reader)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1100, height: 720),
            styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.tabbingMode = .disallowed
        window.backgroundColor = .theme(.windowBackground)
        window.contentView = viewer.view
        viewer.view.sourceJump = sourceJump
        viewer.view.fileNavigation = fileNavigation
        window.setFrameAutosaveName("commitDiff:\(workflow.repository.root.path)")
        super.init(window: window)
        window.delegate = self
        viewer.onCommitScopeChange = { [weak self] source, scope in
            guard let self else { return }
            self.workflow.applyDiffSelection(scope, document: self.viewer.view.document, for: source.path)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    var isVisible: Bool { window?.isVisible == true }

    var shownPath: RepoPath? { viewer.source?.path }

    /// Показать дифф файла и вывести окно вперёд.
    func show(_ entry: StatusEntry) {
        display(entry)
        if window?.isVisible != true { window?.center() }
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
    }

    /// Сменить файл, не трогая порядок окон (выделение в панели переехало).
    func display(_ entry: StatusEntry) {
        let source: DiffSource = entry.kind == .untracked ? .untracked(entry.path) : .workingTree(entry.path)
        window?.title = String(localized: "Diff: \(entry.path.rawValue)", table: "UIGit", comment: "Diff window title with file path")
        head = workflow.repository.status?.branch.head
        viewer.show(source, selection: workflow.inclusion.viewerSelection(for: entry.path))
    }

    /// Репозиторий обновился. Тот же HEAD — дифф перечитывается с переносом выбора блоков;
    /// новый HEAD (коммит) — выбор берётся из модели заново: дифф строится от другого HEAD.
    func repositoryChanged() {
        guard isVisible, let source = viewer.source else { return }
        let currentHead = workflow.repository.status?.branch.head
        if currentHead != head {
            head = currentHead
            viewer.show(source, selection: workflow.inclusion.viewerSelection(for: source.path))
        } else {
            viewer.reload()
        }
    }
}
